use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use tauri::{AppHandle, LogicalPosition, LogicalSize, Manager, PhysicalPosition, PhysicalRect, PhysicalSize, Rect, WebviewUrl, WebviewWindow, WebviewWindowBuilder, WindowEvent};

const WIDTH: f64 = 376.0;
const GAP: f64 = 8.0;
/// On Linux the panel is a normal window. Wayland lets no app place its own windows, and some desktops show no tray at all.
const IS_WINDOW: bool = cfg!(target_os = "linux");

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
    let window = WebviewWindowBuilder::new(app, "panel", WebviewUrl::App("index.html".into())).title("Gaugewell").inner_size(WIDTH, 480.0).visible(false);
    let window = if IS_WINDOW { window.min_inner_size(WIDTH, 320.0) } else { window.decorations(false).resizable(false).skip_taskbar(true).always_on_top(true).visible_on_all_workspaces(true).shadow(true) }.build()?;
    let handle = app.clone();
    window.on_window_event(move |event| match event {
        // A click anywhere else closes it, like any other tray panel.
        WindowEvent::Focused(false) if !IS_WINDOW && !handle.state::<Panel>().pinned && !handle.state::<Panel>().waits.load(Ordering::SeqCst) => hide(&handle),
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

pub fn is_visible(app: &AppHandle) -> bool { window(app).is_some_and(|w| w.is_visible().unwrap_or(false)) }

/// A normal window can be open behind others, and then nobody reads it.
pub fn is_seen(app: &AppHandle) -> bool { is_visible(app) && (!IS_WINDOW || window(app).is_some_and(|w| w.is_focused().unwrap_or(false))) }

pub fn hide(app: &AppHandle) {
    introduced(app);
    let Some(window) = window(app) else { return };
    if window.is_visible().unwrap_or(false) { *app.state::<Panel>().hidden_at.lock().unwrap() = Some(Instant::now()); let _ = window.hide(); }
}

pub fn toggle(app: &AppHandle, icon: Rect) {
    // The click on the icon has already taken the focus, which closed the panel.
    let just_hidden = app.state::<Panel>().hidden_at.lock().unwrap().is_some_and(|t| t.elapsed() < Duration::from_millis(250));
    if just_hidden { return; }
    if is_visible(app) { hide(app); } else { show(app, Some(icon)); }
}

pub fn show(app: &AppHandle, icon: Option<Rect>) {
    let Some(window) = window(app) else { return };
    if IS_WINDOW {
        let _ = window.show();
        let _ = window.unminimize();
        let _ = window.set_focus();
        return;
    }
    let scale = window.scale_factor().unwrap_or(1.0);
    *app.state::<Panel>().anchor.lock().unwrap() = icon.map(|r| PhysicalRect { position: r.position.to_physical(scale), size: r.size.to_physical(scale) });
    place(app, &window);
    let _ = window.show();
    // A screen with another scale changes the size only now.
    place(app, &window);
    let _ = window.set_focus();
}

/// The content says how tall it is, and how large the page is now.
pub fn fit(app: &AppHandle, height: f64, (width, current): (f64, f64)) {
    if !height.is_finite() { return; }
    let Some(window) = window(app) else { return };
    let state = app.state::<Panel>();
    if !IS_WINDOW {
        *state.height.lock().unwrap() = height.clamp(120.0, 4000.0);
        return place(app, &window);
    }
    // A normal window grows with its first content and is never pulled back from the size the user gave it.
    let room = window.current_monitor().ok().flatten().map_or(700.0, |m| f64::from(m.size().height) / m.scale_factor() * 0.8);
    let height = height.min(room);
    let mut tallest = state.height.lock().unwrap();
    if height <= *tallest { return; }
    *tallest = height;
    drop(tallest);
    // The page's own size. What the window reports can include the frame and shadow that GNOME lets it draw.
    if height > current { let _ = window.set_size(LogicalSize::new(width.max(WIDTH), height)); }
}

/// A place on the screens. On macOS in points, elsewhere in pixels.
#[derive(Debug, Clone, Copy, PartialEq)]
struct Area { x: f64, y: f64, width: f64, height: f64 }

impl Area {
    fn right(&self) -> f64 { self.x + self.width }
    fn bottom(&self) -> f64 { self.y + self.height }
    fn middle(&self) -> (f64, f64) { (self.x + self.width / 2.0, self.y + self.height / 2.0) }
    fn has(&self, (x, y): (f64, f64)) -> bool { (self.x..self.right()).contains(&x) && (self.y..self.bottom()).contains(&y) }
    fn scaled(self, by: f64) -> Area { Area { x: self.x * by, y: self.y * by, width: self.width * by, height: self.height * by } }
}

/// Beside the icon, or in the corner where it usually is, and always inside `work`, the screen without its bars.
/// A bar that hides itself is not left out of `work`, but it is there while its icon is clicked, so the panel keeps off it too.
fn spot(screen: Area, mut work: Area, icon: Option<Area>, width: f64, height: f64, gap: f64) -> Area {
    let is_low = icon.map_or(!cfg!(target_os = "macos"), |i| i.middle().1 > screen.middle().1);
    if let Some(icon) = icon {
        // Only a bar along the top or the bottom. Beside a bar at the side the panel stands next to the icon anyway.
        let is_at_edge = icon.y - screen.y < icon.height || screen.bottom() - icon.bottom() < icon.height;
        let (top, bottom) = match (is_at_edge, is_low) { (true, false) => (work.y.max(icon.bottom()), work.bottom()), (true, true) => (work.y, work.bottom().min(icon.y)), _ => (work.y, work.bottom()) };
        (work.y, work.height) = (top, bottom - top);
    }
    let height = height.min(work.height - 2.0 * gap);
    let (left, right) = (work.x + gap, work.right() - gap - width);
    let x = icon.map_or(right, |i| i.middle().0 - width / 2.0).clamp(left, right.max(left));
    let (top, bottom) = (work.y + gap, work.bottom() - gap - height);
    let y = icon.map_or(if is_low { bottom } else { top }, |i| if is_low { i.y - height } else { i.bottom() }).clamp(top, bottom.max(top));
    Area { x, y, width, height }
}

fn place(app: &AppHandle, window: &WebviewWindow) {
    let state = app.state::<Panel>();
    let anchor = state.anchor.lock().unwrap().map(|r| Area { x: r.position.x, y: r.position.y, width: r.size.width, height: r.size.height });
    // macOS counts in points across all screens, and every pixel figure here is points times the scale of its own screen.
    let points = cfg!(target_os = "macos");
    let unit = |scale: f64| if points { 1.0 / scale } else { 1.0 };
    let screens: Vec<(Area, Area, f64)> = window.available_monitors().unwrap_or_default().iter().chain(window.primary_monitor().ok().flatten().iter()).map(|m| {
        let (scale, work) = (m.scale_factor(), m.work_area());
        let screen = Area { x: m.position().x.into(), y: m.position().y.into(), width: m.size().width.into(), height: m.size().height.into() };
        let work = Area { x: work.position.x.into(), y: work.position.y.into(), width: work.size.width.into(), height: work.size.height.into() };
        (screen.scaled(unit(scale)), work.scaled(unit(scale)), scale)
    }).collect();
    let found = anchor.and_then(|icon| screens.iter().find_map(|(screen, work, scale)| { let icon = icon.scaled(unit(*scale)); screen.has(icon.middle()).then_some((*screen, *work, *scale, Some(icon))) }));
    // The primary screen was put last.
    let Some((screen, work, scale, icon)) = found.or_else(|| screens.last().map(|(a, b, c)| (*a, *b, *c, None))) else { return };
    let size = if points { 1.0 } else { scale };
    let place = spot(screen, work, icon, WIDTH * size, *state.height.lock().unwrap() * size, GAP * size);
    if points {
        let _ = window.set_size(LogicalSize::new(place.width, place.height));
        let _ = window.set_position(LogicalPosition::new(place.x, place.y));
        return;
    }
    let position = PhysicalPosition::new(place.x.round() as i32, place.y.round() as i32);
    // First the screen, then the size: moving to a screen with another scale would scale the size again.
    let _ = window.set_position(position);
    let _ = window.set_size(PhysicalSize::new(place.width.round() as u32, place.height.round() as u32));
    // Windows counts an invisible border as part of the window.
    let border = match (window.inner_position(), window.outer_position()) { (Ok(inner), Ok(outer)) => (inner.x - outer.x, inner.y - outer.y), _ => (0, 0) };
    let _ = window.set_position(PhysicalPosition::new(position.x - border.0, position.y - border.1));
}

#[cfg(test)]
mod tests {
    use super::*;
    fn area(x: f64, y: f64, width: f64, height: f64) -> Area { Area { x, y, width, height } }

    #[test]
    fn the_panel_keeps_off_the_bars() {
        let screen = area(0.0, 0.0, 1440.0, 900.0);
        // A taskbar at the bottom, a tray icon in it, and one in the window behind the arrow.
        let work = area(0.0, 0.0, 1440.0, 852.0);
        assert_eq!(spot(screen, work, Some(area(1300.0, 860.0, 24.0, 32.0)), 376.0, 500.0, 8.0), area(1056.0, 344.0, 376.0, 500.0));
        assert_eq!(spot(screen, work, Some(area(1100.0, 780.0, 40.0, 40.0)), 376.0, 500.0, 8.0), area(932.0, 280.0, 376.0, 500.0));
        // A menu bar that hides itself counts as free space, and the panel must not cover it.
        assert_eq!(spot(screen, screen, Some(area(1000.0, 0.0, 30.0, 24.0)), 376.0, 2000.0, 8.0), area(827.0, 32.0, 376.0, 860.0));
        // The same for a taskbar that hides itself.
        assert_eq!(spot(screen, screen, Some(area(1300.0, 860.0, 24.0, 32.0)), 376.0, 2000.0, 8.0), area(1056.0, 8.0, 376.0, 844.0));
        // A screen to the left.
        let left = area(-3840.0, -199.0, 3840.0, 2160.0);
        assert_eq!(spot(left, left, Some(area(-400.0, -199.0, 30.0, 24.0)), 376.0, 500.0, 8.0), area(-573.0, -167.0, 376.0, 500.0));
    }
}
