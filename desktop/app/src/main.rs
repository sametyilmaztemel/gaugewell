#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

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
    let result = away(app.clone(), move |a| a.center.sign_in(kind, email.as_deref()).map(|k| k.name).map_err(|e| e.message)).await;
    App::refresh(&app, false);
    result
}

#[tauri::command]
fn cancel_sign_in(app: State<App>) { app.center.cancel_sign_in(); }

#[tauri::command]
async fn remove_account(app: AppHandle, id: String) -> Answer<()> { away(app, move |a| a.center.remove(&id).map_err(|e| e.message)).await }

#[tauri::command]
fn find_existing(app: AppHandle, state: State<App>) { state.center.restore_existing(); App::refresh(&app, true); }

#[tauri::command]
fn set_settings(app: AppHandle, state: State<App>, settings: state::Settings) -> Answer<()> {
    // The panel that opened by itself has been read.
    if settings.knows_tray && settings.last_version == env!("CARGO_PKG_VERSION") { panel::introduced(&app); }
    state.set_settings(settings)?;
    state.changed(&app);
    Ok(())
}

#[tauri::command]
async fn look_for_update(app: AppHandle) { updates::look(app, true).await; }

#[tauri::command]
async fn install_update(app: AppHandle) { updates::install(app).await; }

#[tauri::command]
fn fit(app: AppHandle, height: f64) { panel::fit(&app, height); }

#[tauri::command]
fn hide(app: AppHandle) { panel::hide(&app); }

#[tauri::command]
fn autostart(app: AppHandle, on: bool) -> Answer<()> {
    let result = if on { app.autolaunch().enable() } else { app.autolaunch().disable() };
    let _ = app.state::<LoginItem>().0.set_checked(app.autolaunch().is_enabled().unwrap_or(false));
    app.state::<App>().changed(&app);
    result.map_err(|e| e.to_string())
}

/// The tray menu's check for starting with the computer.
struct LoginItem(CheckMenuItem<tauri::Wry>);

#[tauri::command]
fn quit(app: AppHandle) { app.exit(0); }

fn main() {
    let Some(paths) = Paths::detect() else { eprintln!("Gaugewell: no home folder"); std::process::exit(1) };
    // For trying the panel without a tray: it opens at once and stays.
    let pinned = std::env::args().any(|a| a == "--pinned");
    let mut builder = tauri::Builder::default();
    if !pinned { builder = builder.plugin(tauri_plugin_single_instance::init(|app, _, _| panel::show(app, None))); }
    let app = builder
        .plugin(tauri_plugin_autostart::init(tauri_plugin_autostart::MacosLauncher::LaunchAgent, None))
        .plugin(tauri_plugin_updater::Builder::new().build())
        .manage(App::new(paths))
        .manage(updates::Updates::default())
        .manage(panel::Panel::new(pinned))
        .invoke_handler(tauri::generate_handler![snapshot, refresh, add_key, sign_in, cancel_sign_in, remove_account, find_existing, set_settings, look_for_update, install_update, fit, hide, autostart, quit])
        .setup(move |app| {
            #[cfg(target_os = "macos")]
            app.set_activation_policy(tauri::ActivationPolicy::Accessory);
            let handle = app.handle().clone();
            tray(&handle)?;
            panel::create(&handle)?;
            // Nobody finds a tray icon that Windows has put behind an arrow, so the first start shows the panel.
            // After an update it says that the new version runs.
            if pinned || app.state::<App>().wants_attention() { panel::introduce(&handle); }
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

fn tray(app: &AppHandle) -> tauri::Result<()> {
    let open = MenuItem::with_id(app, "open", "Open", true, None::<&str>)?;
    let refresh = MenuItem::with_id(app, "refresh", "Refresh", true, None::<&str>)?;
    let login = CheckMenuItem::with_id(app, "login", "Start when I sign in", true, app.autolaunch().is_enabled().unwrap_or(false), None::<&str>)?;
    let quit = MenuItem::with_id(app, "quit", "Quit", true, None::<&str>)?;
    let menu = Menu::with_items(app, &[&open, &refresh, &PredefinedMenuItem::separator(app)?, &login, &PredefinedMenuItem::separator(app)?, &quit])?;
    app.manage(LoginItem(login));
    TrayIconBuilder::with_id("tray")
        .icon(tauri::image::Image::from_bytes(include_bytes!("../icons/tray.png"))?)
        .tooltip("Gaugewell")
        .menu(&menu)
        .show_menu_on_left_click(false)
        .on_menu_event(move |app, event| match event.id().as_ref() {
            "open" => panel::show(app, None),
            "refresh" => App::refresh(app, true),
            "login" => {
                let _ = autostart(app.clone(), !app.autolaunch().is_enabled().unwrap_or(false));
            }
            "quit" => app.exit(0),
            _ => {}
        })
        .on_tray_icon_event(|tray, event| {
            if let TrayIconEvent::Click { button: MouseButton::Left, button_state: MouseButtonState::Up, rect, .. } = event { panel::toggle(tray.app_handle(), rect); }
        })
        .build(app)?;
    Ok(())
}
