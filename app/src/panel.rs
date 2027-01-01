use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use tauri::{AppHandle, Manager, PhysicalPosition, PhysicalRect, PhysicalSize, Rect, WebviewUrl, WebviewWindow, WebviewWindowBuilder, WindowEvent};

const WIDTH: f64 = 376.0;
const GAP: f64 = 8.0;

pub struct Panel {
    pinned: bool,
    /// The first start: another window may take the focus at once, and the panel must still be seen.
    waits: AtomicBool,
    /// Where the tray icon was when the panel opened.
    anchor: Mutex<Option<PhysicalRect<f64, f64>>>,
    hidden_at: Mutex<Option<Instant>>,
    height: Mutex<f64>,
}
impl Panel { pub fn new(pinned: bool) -> Panel { Panel { pinned, waits: AtomicBool::new(false), anchor: Mutex::new(None), hidden_at: Mutex::new(None), height: Mutex::new(480.0) } } }

fn window(app: &AppHandle) -> Option<WebviewWindow> { app.get_webview_window("panel") }

pub fn create(app: &AppHandle) -> tauri::Result<()> {
    let window = WebviewWindowBuilder::new(app, "panel", WebviewUrl::App("index.html".into()))
        .title("Gaugewell").inner_size(WIDTH, 480.0).visible(false).decorations(false).resizable(false).skip_taskbar(true).always_on_top(true).visible_on_all_workspaces(true).shadow(true).build()?;
    let handle = app.clone();
    window.on_window_event(move |event| match event {
        // A click anywhere else closes it, like any other tray panel.
        WindowEvent::Focused(false) if !handle.state::<Panel>().pinned && !handle.state::<Panel>().waits.load(Ordering::SeqCst) => hide(&handle),
        WindowEvent::CloseRequested { api, .. } => { api.prevent_close(); hide(&handle); }
        _ => {}
    });
    Ok(())
}

/// Shows the panel until the user closes it or has read where the icon is.
pub fn introduce(app: &AppHandle) {
    app.state::<Panel>().waits.store(true, Ordering::SeqCst);
    show(app, None);
}
pub fn introduced(app: &AppHandle) { app.state::<Panel>().waits.store(false, Ordering::SeqCst); }

pub fn hide(app: &AppHandle) {
    introduced(app);
    let Some(window) = window(app) else { return };
    if window.is_visible().unwrap_or(false) { *app.state::<Panel>().hidden_at.lock().unwrap() = Some(Instant::now()); let _ = window.hide(); }
}

pub fn toggle(app: &AppHandle, icon: Rect) {
    // The click on the icon has already taken the focus, which closed the panel.
    let just_hidden = app.state::<Panel>().hidden_at.lock().unwrap().is_some_and(|t| t.elapsed() < Duration::from_millis(250));
    if just_hidden { return; }
    if window(app).is_some_and(|w| w.is_visible().unwrap_or(false)) { hide(app); } else { show(app, Some(icon)); }
}

pub fn show(app: &AppHandle, icon: Option<Rect>) {
    let Some(window) = window(app) else { return };
    let scale = window.scale_factor().unwrap_or(1.0);
    *app.state::<Panel>().anchor.lock().unwrap() = icon.map(|r| PhysicalRect { position: r.position.to_physical(scale), size: r.size.to_physical(scale) });
    place(app, &window);
    let _ = window.show();
    // A screen with another scale changes the size only now.
    place(app, &window);
    let _ = window.set_focus();
}

/// The content says how tall it is.
pub fn fit(app: &AppHandle, height: f64) {
    if !height.is_finite() { return; }
    *app.state::<Panel>().height.lock().unwrap() = height.clamp(120.0, 4000.0);
    if let Some(window) = window(app) { place(app, &window); }
}

/// Beside the tray icon, or in the corner where the tray usually is, and always inside the screen without the taskbar.
fn place(app: &AppHandle, window: &WebviewWindow) {
    let state = app.state::<Panel>();
    let anchor = *state.anchor.lock().unwrap();
    let monitor = anchor.and_then(|a| app.monitor_from_point(a.position.x, a.position.y).ok().flatten()).or_else(|| window.primary_monitor().ok().flatten());
    let Some(monitor) = monitor else { return };
    let (scale, area) = (monitor.scale_factor(), monitor.work_area());
    let gap = GAP * scale;
    let (left, top) = (f64::from(area.position.x) + gap, f64::from(area.position.y) + gap);
    let (width, room) = (WIDTH * scale, f64::from(area.size.height) - 2.0 * gap);
    let height = (*state.height.lock().unwrap() * scale).min(room);
    let (right, bottom) = (f64::from(area.position.x) + f64::from(area.size.width) - gap - width, f64::from(area.position.y) + f64::from(area.size.height) - gap - height);
    let (x, y) = match anchor {
        Some(icon) => {
            let middle = icon.position.y + icon.size.height / 2.0;
            let is_low = middle > f64::from(monitor.position().y) + f64::from(monitor.size().height) / 2.0;
            (icon.position.x + icon.size.width / 2.0 - width / 2.0, if is_low { icon.position.y - height } else { icon.position.y + icon.size.height })
        }
        None if cfg!(target_os = "macos") => (right, top),
        None => (right, bottom),
    };
    let position = PhysicalPosition::new(x.clamp(left, right.max(left)).round() as i32, y.clamp(top, bottom.max(top)).round() as i32);
    // First the screen, then the size: moving to a screen with another scale would scale the size again.
    let _ = window.set_position(position);
    let _ = window.set_size(PhysicalSize::new(width.round() as u32, height.round() as u32));
    // Windows counts an invisible border as part of the window.
    let border = match (window.inner_position(), window.outer_position()) { (Ok(inner), Ok(outer)) => (inner.x - outer.x, inner.y - outer.y), _ => (0, 0) };
    let _ = window.set_position(PhysicalPosition::new(position.x - border.0, position.y - border.1));
}
