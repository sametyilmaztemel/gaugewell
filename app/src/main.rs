#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod desktop;
mod panel;
mod state;
mod updates;
mod vault;

use gaugewell_core::{clients::Kind, paths::Paths};
use serde_json::Value;
use state::App;
use tauri::menu::{CheckMenuItem, Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Manager, RunEvent, State};
use tauri_plugin_autostart::ManagerExt;
use tauri_plugin_notification::NotificationExt;

type Answer<T> = Result<T, String>;

/// Runs work that may take long away from the window's thread.
async fn away<T: Send + 'static>(app: AppHandle, work: impl FnOnce(&App) -> Answer<T> + Send + 'static) -> Answer<T> {
    tauri::async_runtime::spawn_blocking(move || {
        let result = work(&app.state::<App>());
        app.state::<App>().changed(&app);
        result
    }).await.map_err(|e| e.to_string())?
}

#[tauri::command]
fn snapshot(app: AppHandle, state: State<App>) -> Value {
    let mut value = state.snapshot();
    value["update"] = serde_json::json!(app.state::<updates::Updates>().status());
    value["autostart"] = app.autolaunch().is_enabled().unwrap_or(false).into();
    value
}

#[tauri::command]
fn refresh(app: AppHandle) { App::refresh(&app, true); }

#[tauri::command]
async fn add_key(app: AppHandle, kind: Kind, key: String) -> Answer<String> { away(app, move |a| a.center.add_key(kind, &key).map(|k| k.name).map_err(|e| e.message)).await }

#[tauri::command]
async fn sign_in(app: AppHandle, kind: Kind, email: Option<String>) -> Answer<String> {
    let result = away(app.clone(), move |a| {
        let account = a.center.sign_in(kind, email.as_deref()).map_err(|e| e.message)?;
        // Signing in to an account that was hidden brings it back.
        if kind == Kind::Claude { a.change_settings(|s| s.hidden.retain(|h| *h != account.name && Some(h) != account.account_id.as_ref()))?; }
        Ok(account.name)
    }).await;
    App::rescan(&app);
    App::refresh(&app, false);
    result
}

#[tauri::command]
fn cancel_sign_in(app: State<App>) { app.center.cancel_sign_in(); }

#[tauri::command]
async fn remove_account(app: AppHandle, id: String) -> Answer<()> { away(app, move |a| a.center.remove(&id).map_err(|e| e.message)).await }

#[tauri::command]
fn find_existing(app: AppHandle, state: State<App>) { state.center.restore_existing(); App::refresh(&app, true); }

/// Takes only what changed.
#[tauri::command]
fn change_settings(app: AppHandle, state: State<App>, part: Value) -> Answer<()> {
    let result = state.merge_settings(part);
    // The panel that opened by itself has been read.
    if !state.wants_attention() { panel::introduced(&app); }
    state.changed(&app);
    result
}

#[tauri::command]
fn type_email(app: AppHandle, state: State<App>, account: String, email: String) -> Answer<()> {
    state.type_email(&account, &email)?;
    App::rescan(&app);
    Ok(())
}

#[tauri::command]
fn set_server(app: AppHandle, state: State<App>, host: String) -> Answer<()> {
    state.set_server(&host)?;
    App::refresh(&app, false);
    Ok(())
}

#[tauri::command]
async fn set_credit(app: AppHandle, amount: Option<String>) -> Answer<()> { away(app, move |a| amount.map_or_else(|| a.remove_credit(), |text| a.set_credit(&text))).await }

// Claude Desktop profiles

/// Runs work on the profiles and looks at them again afterwards.
async fn on_profiles<T: Send + 'static>(app: AppHandle, work: impl FnOnce(&App, &dyn Fn()) -> Answer<T> + Send + 'static) -> Answer<T> {
    tauri::async_runtime::spawn_blocking(move || {
        let state = app.state::<App>();
        let result = work(&state, &|| state.changed(&app));
        state.desktop.look(false);
        state.changed(&app);
        result
    }).await.map_err(|e| e.to_string())?
}

#[tauri::command]
async fn open_profile(app: AppHandle, id: u32) -> Answer<()> { on_profiles(app, move |a, changed| a.desktop.open(id, a.settings().syncs_ssh, changed)).await }

#[tauri::command]
async fn close_profile(app: AppHandle, id: u32) -> Answer<()> { on_profiles(app, move |a, changed| a.desktop.close(id, changed)).await }

/// `agreed` are the open profiles that the question to the user named.
#[tauri::command]
async fn update_profile(app: AppHandle, id: u32, agreed: Vec<u32>) -> Answer<()> { on_profiles(app, move |a, changed| a.desktop.update(id, &agreed, changed)).await }

#[tauri::command]
async fn create_profile(app: AppHandle) -> Answer<String> { on_profiles(app, |a, changed| a.desktop.create(a.settings().syncs_ssh, changed)).await }

#[tauri::command]
async fn check_claude(app: AppHandle) -> Answer<()> { on_profiles(app, |a, changed| { a.desktop.check(changed); Ok(()) }).await }

#[tauri::command]
fn dismiss_notice(app: AppHandle, state: State<App>) { state.desktop.dismiss(); state.changed(&app); }

#[tauri::command]
async fn look_for_update(app: AppHandle) { updates::look(app, true).await; }

#[tauri::command]
async fn install_update(app: AppHandle) { updates::install(app).await; }

#[tauri::command]
fn fit(app: AppHandle, height: f64, page: (f64, f64)) { panel::fit(&app, height, page); }

#[tauri::command]
fn hide(app: AppHandle) { panel::hide(&app); }

#[tauri::command]
fn autostart(app: AppHandle, on: bool) -> Answer<()> {
    let result = if on { app.autolaunch().enable() } else { app.autolaunch().disable() };
    let _ = app.state::<LoginItem>().0.set_checked(app.autolaunch().is_enabled().unwrap_or(false));
    app.state::<App>().changed(&app);
    result.map_err(|e| e.to_string())
}

/// The main numbers in the tray menu. Linux has no tooltips, and a click on the icon opens this menu.
#[cfg(target_os = "linux")]
struct Numbers(MenuItem<tauri::Wry>, MenuItem<tauri::Wry>);

/// The tray menu's check for starting with the computer.
struct LoginItem(CheckMenuItem<tauri::Wry>);

#[tauri::command]
fn quit(app: AppHandle) -> Answer<()> { leave(&app) }

/// Ends the app, but not while Claude windows are closed for an update: nobody would open them again.
fn leave(app: &AppHandle) -> Answer<()> {
    if app.state::<App>().desktop.is_working() { return Err("You can quit once the Claude profiles are open again.".into()); }
    app.exit(0);
    Ok(())
}

/// Cmd+Q, signing out and other apps end an app on macOS without asking it, unless its delegate has this method.
#[cfg(target_os = "macos")]
fn guard_quitting(app: &AppHandle) {
    use objc2::{class, ffi, msg_send, runtime::{AnyObject, Imp, Sel}, sel};
    static APP: std::sync::OnceLock<AppHandle> = std::sync::OnceLock::new();
    extern "C-unwind" fn should_terminate(_: *mut AnyObject, _: Sel, _: *mut AnyObject) -> usize {
        let Some(app) = APP.get() else { return 1 };
        if !app.state::<App>().desktop.is_working() { return 1; }
        panel::show(app, None);
        0
    }
    let _ = APP.set(app.clone());
    // SAFETY: on the main thread, with the signature that AppKit documents. The delegate is taken off and put back,
    // because AppKit may have noted before which methods it has; `delegate` keeps it alive meanwhile.
    unsafe {
        let shared: *mut AnyObject = msg_send![class!(NSApplication), sharedApplication];
        let delegate: Option<objc2::rc::Retained<AnyObject>> = msg_send![shared, delegate];
        let Some(delegate) = delegate else { return };
        let method: extern "C-unwind" fn(*mut AnyObject, Sel, *mut AnyObject) -> usize = should_terminate;
        ffi::class_addMethod(std::ptr::from_ref(delegate.class()).cast_mut(), sel!(applicationShouldTerminate:), std::mem::transmute::<_, Imp>(method), c"Q@:@".as_ptr());
        let _: () = msg_send![shared, setDelegate: std::ptr::null::<AnyObject>()];
        let _: () = msg_send![shared, setDelegate: &*delegate];
    }
}

/// A start with the computer stays in the background. Any other start on Linux shows the window, because there may be no icon to open it with.
const BACKGROUND: &str = "--background";
/// Set for the start after an update, which gets the arguments of the start before it.
pub const UPDATED: &str = "GAUGEWELL_UPDATED";

fn main() {
    // With some graphics drivers WebKit draws an empty window without this.
    #[cfg(target_os = "linux")]
    if std::env::var_os("WEBKIT_DISABLE_DMABUF_RENDERER").is_none() { std::env::set_var("WEBKIT_DISABLE_DMABUF_RENDERER", "1"); }
    let Some(paths) = Paths::detect() else { eprintln!("Gaugewell: no home folder"); std::process::exit(1) };
    // For trying the panel without a tray: it opens at once and stays.
    let pinned = std::env::args().any(|a| a == "--pinned");
    let mut builder = tauri::Builder::default();
    if !pinned { builder = builder.plugin(tauri_plugin_single_instance::init(|app, _, _| panel::show(app, None))); }
    let app = builder
        .plugin(tauri_plugin_autostart::init(tauri_plugin_autostart::MacosLauncher::LaunchAgent, cfg!(target_os = "linux").then(|| vec![BACKGROUND])))
        .plugin(tauri_plugin_updater::Builder::new().build())
        .plugin(tauri_plugin_notification::init())
        .manage(App::new(paths))
        .manage(updates::Updates::default())
        .manage(panel::Panel::new(pinned))
        .invoke_handler(tauri::generate_handler![snapshot, refresh, add_key, sign_in, cancel_sign_in, remove_account, find_existing, change_settings, type_email, set_server, set_credit, open_profile, close_profile, update_profile, create_profile, check_claude, dismiss_notice, look_for_update, install_update, fit, hide, autostart, quit])
        .setup(move |app| {
            #[cfg(target_os = "macos")]
            { app.set_activation_policy(tauri::ActivationPolicy::Accessory); guard_quitting(app.handle()); }
            let handle = app.handle().clone();
            // Without the system's tray library this panics. The window does not need it.
            #[cfg(target_os = "linux")]
            if !std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| tray(&handle))).is_ok_and(|r| r.is_ok()) { eprintln!("Gaugewell: no tray icon"); }
            #[cfg(not(target_os = "linux"))]
            tray(&handle)?;
            panel::create(&handle)?;
            // Nobody finds a tray icon that Windows has put behind an arrow, so the first start shows the panel.
            // After an update it says that the new version runs.
            let _ = handle.notification().on_action({ let app = handle.clone(); move |_| { let app = app.clone(); let _ = app.clone().run_on_main_thread(move || panel::show(&app, None)); } });
            let quiet = app.state::<App>().was_updated_quietly();
            if quiet { updates::tell_quiet_update(&handle); }
            let background = quiet || (std::env::args().any(|a| a == BACKGROUND) && std::env::var_os(UPDATED).is_none());
            if pinned || (!background && app.state::<App>().wants_attention()) { panel::introduce(&handle); }
            if cfg!(target_os = "linux") && !background { panel::show(&handle, None); }
            // `--update` installs a newer version without a click.
            if std::env::args().any(|a| a == "--update") {
                let app = handle.clone();
                tauri::async_runtime::spawn(updates::look_and_install(app));
            }
            App::start(handle);
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("the app could not start");
    app.run(|app, event| match event {
        // Without a window the app goes on in the tray.
        RunEvent::ExitRequested { api, code: None, .. } => api.prevent_exit(),
        RunEvent::Exit => app.state::<App>().close(),
        _ => {}
    });
}

/// With a dot while a newer version waits.
fn tray_icon(has_news: bool) -> tauri::Result<tauri::image::Image<'static>> {
    #[cfg(target_os = "macos")]
    let data: &[u8] = if has_news { include_bytes!("../icons/menu-bar-news.png") } else { include_bytes!("../icons/menu-bar.png") };
    #[cfg(not(target_os = "macos"))]
    let data: &[u8] = if has_news { include_bytes!("../icons/tray-news.png") } else { include_bytes!("../icons/tray.png") };
    tauri::image::Image::from_bytes(data)
}

/// Draws the dot or takes it away, when that has changed.
pub fn mark_tray(app: &AppHandle, has_news: bool) {
    static SHOWN: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
    let Some(tray) = app.tray_by_id("tray") else { return };
    if SHOWN.swap(has_news, std::sync::atomic::Ordering::SeqCst) == has_news { return; }
    #[cfg(target_os = "macos")]
    let drawn = tray_icon(has_news).and_then(|icon| tray.set_icon_templated(Some(icon)));
    #[cfg(not(target_os = "macos"))]
    let drawn = tray_icon(has_news).and_then(|icon| tray.set_icon(Some(icon)));
    // The next change tries again.
    if drawn.is_err() { SHOWN.store(!has_news, std::sync::atomic::Ordering::SeqCst); }
}

fn tray(app: &AppHandle) -> tauri::Result<()> {
    let open = MenuItem::with_id(app, "open", "Open", true, None::<&str>)?;
    let refresh = MenuItem::with_id(app, "refresh", "Refresh", true, None::<&str>)?;
    let login = CheckMenuItem::with_id(app, "login", "Start when I sign in", true, app.autolaunch().is_enabled().unwrap_or(false), None::<&str>)?;
    let quit = MenuItem::with_id(app, "quit", "Quit", true, None::<&str>)?;
    let menu = Menu::with_items(app, &[&open, &refresh, &PredefinedMenuItem::separator(app)?, &login, &PredefinedMenuItem::separator(app)?, &quit])?;
    app.manage(LoginItem(login));
    #[cfg(target_os = "linux")]
    {
        let (today, limit) = (MenuItem::with_id(app, "today", "Reading…", false, None::<&str>)?, MenuItem::with_id(app, "limit", "No limits yet", false, None::<&str>)?);
        menu.prepend_items(&[&today, &limit, &PredefinedMenuItem::separator(app)?])?;
        app.manage(Numbers(today, limit));
    }
    let builder = TrayIconBuilder::with_id("tray");
    // macOS colours the icon to fit the menu bar.
    #[cfg(target_os = "macos")]
    let builder = builder.icon_templated(tray_icon(false)?);
    #[cfg(not(target_os = "macos"))]
    let builder = builder.icon(tray_icon(false)?);
    builder
        .tooltip("Gaugewell")
        .menu(&menu)
        .show_menu_on_left_click(false)
        .on_menu_event(move |app, event| match event.id().as_ref() {
            "open" => panel::show(app, None),
            "refresh" => App::refresh(app, true),
            "login" => {
                let _ = autostart(app.clone(), !app.autolaunch().is_enabled().unwrap_or(false));
            }
            "quit" => if leave(app).is_err() { panel::show(app, None); },
            _ => {}
        })
        .on_tray_icon_event(|tray, event| {
            if let TrayIconEvent::Click { button: MouseButton::Left, button_state: MouseButtonState::Up, rect, .. } = event { panel::toggle(tray.app_handle(), rect); }
        })
        .build(app)?;
    Ok(())
}
