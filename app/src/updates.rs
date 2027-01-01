//! Looks for a newer version among the releases on GitHub, and installs it when the user asks.
//! The updater accepts only files that were signed with the key whose public half is in `tauri.conf.json`.
use crate::state::App;
use serde::Serialize;
use std::sync::Mutex;
use std::time::{Duration, Instant};
use tauri::{AppHandle, Manager};
use tauri::utils::{config::BundleType, platform::bundle_type};
use tauri_plugin_notification::NotificationExt;
use tauri_plugin_updater::{Update, UpdaterExt};

const INTERVAL: Duration = Duration::from_secs(24 * 3600);
/// After a look that failed: the computer may just have been offline.
const RETRY: Duration = Duration::from_secs(30 * 60);

/// What the panel shows.
#[derive(Debug, Clone, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    pub checking: bool,
    /// The newer version.
    pub version: Option<String>,
    /// Percent of the download, or nothing while none is under way.
    pub progress: Option<u8>,
    /// The download is complete and the installer is about to take over.
    pub installing: bool,
    pub problem: Option<String>,
    /// The last look found nothing newer.
    pub is_latest: bool,
    /// Installing needs the user's password, so it cannot happen without them.
    pub asks_password: bool,
}

#[derive(Default)]
pub struct Updates { status: Mutex<Status>, found: Mutex<Option<Update>>, next_look: Mutex<Option<Instant>>, next_quiet: Mutex<Option<Instant>> }

impl Updates {
    pub fn status(&self) -> Status { Status { asks_password: asks_password(), ..self.status.lock().unwrap().clone() } }

    fn change(&self, app: &AppHandle, edit: impl FnOnce(&mut Status)) {
        edit(&mut self.status.lock().unwrap());
        app.state::<App>().changed(app);
    }

    /// Takes the status for one piece of work, so that two never run at once.
    fn begin(&self, edit: impl FnOnce(&mut Status)) -> bool {
        let mut status = self.status.lock().unwrap();
        if status.checking || status.progress.is_some() || status.installing { return false; }
        edit(&mut status);
        true
    }

    pub fn is_due(&self) -> bool { self.next_look.lock().unwrap().is_none_or(|t| Instant::now() >= t) }
}

/// The Linux packages belong to the system, and only an administrator changes them.
fn asks_password() -> bool { matches!(bundle_type(), Some(BundleType::Deb | BundleType::Rpm)) }

/// Says it in the system's own way. A click opens the panel.
fn notify(app: &AppHandle, title: String, text: &str) {
    if let Err(error) = app.notification().builder().title(title).body(text).show() { eprintln!("Gaugewell: no notification: {error}"); }
}

/// The start after an update that nobody clicked for.
pub fn tell_quiet_update(app: &AppHandle) { notify(app, format!("Gaugewell was updated to {}", env!("CARGO_PKG_VERSION")), "It installed the new version by itself. Settings has the switch for that."); }

/// Names a newer version once. Someone who has the panel open sees it there.
fn announce(app: &AppHandle, version: &str, asked: bool) {
    let state = app.state::<App>();
    let settings = state.settings();
    if settings.announced_version == version { return; }
    let _ = state.change_settings(|s| s.announced_version = version.into());
    let installs = settings.installs_updates && !asks_password();
    if !asked && !installs && !crate::panel::is_visible(app) { notify(app, format!("Gaugewell {version} is available"), "Open Gaugewell and press Update to install it."); }
}

/// Installs what was found while nobody is looking. Called every minute, so a bad moment only delays it.
pub fn install_quietly(app: &AppHandle) {
    let (updates, state) = (app.state::<Updates>(), app.state::<App>());
    let Some(version) = updates.status().version else { return };
    if asks_password() || crate::panel::is_visible(app) || state.desktop.is_working() || state.center.is_signing_in() { return; }
    {
        let mut next = updates.next_quiet.lock().unwrap();
        if next.is_some_and(|t| Instant::now() < t) { return; }
        // After a failure the next day is soon enough.
        *next = Some(Instant::now() + INTERVAL);
    }
    // Without this note the new version would open its panel.
    if state.change_settings(|s| s.quiet_update = version).is_err() { return; }
    let app = app.clone();
    tauri::async_runtime::spawn(async move {
        install(app.clone()).await;
        // Only a failure gets here.
        let _ = app.state::<App>().change_settings(|s| s.quiet_update.clear());
    });
}

/// `asked` tells a look that the user wanted from the daily one, which stays quiet about a missing connection.
pub async fn look(app: AppHandle, asked: bool) {
    let updates = app.state::<Updates>();
    if !updates.begin(|s| { s.checking = true; s.problem = None; s.is_latest = false; }) { return; }
    app.state::<App>().changed(&app);
    let before_exit = app.clone();
    let updater = app.updater_builder().timeout(Duration::from_secs(30))
        // A download may take long, but not stand still.
        .configure_client(|client| client.read_timeout(Duration::from_secs(30)))
        // Windows ends the app here. Without the second step its tray icon would stay behind.
        .on_before_exit(move || { before_exit.state::<App>().close(); before_exit.cleanup_before_exit(); })
        .build();
    let answer = match updater { Ok(updater) => updater.check().await, Err(error) => Err(error) };
    *updates.next_look.lock().unwrap() = Some(Instant::now() + if answer.is_ok() { INTERVAL } else { RETRY });
    let newer = answer.as_ref().ok().and_then(|found| found.as_ref().map(|u| u.version.clone()));
    updates.change(&app, |status| {
        status.checking = false;
        match answer {
            Ok(found) => {
                status.version = found.as_ref().map(|u| u.version.clone());
                status.is_latest = found.is_none();
                *updates.found.lock().unwrap() = found;
            }
            // A version that was found before is still there.
            Err(error) if asked => status.problem = Some(format!("Could not look for updates: {error}")),
            Err(_) => {}
        }
    });
    if let Some(version) = newer { announce(&app, &version, asked); }
}

/// Both steps without a click.
pub async fn look_and_install(app: AppHandle) {
    look(app.clone(), true).await;
    // The daily look may have come first. Then this one did nothing, and the answer is still on its way.
    let handle = app.clone();
    let _ = tauri::async_runtime::spawn_blocking(move || while handle.state::<Updates>().status().checking { std::thread::sleep(Duration::from_millis(100)); }).await;
    install(app.clone()).await;
    if let Some(problem) = app.state::<Updates>().status().problem { eprintln!("Gaugewell: {problem}"); }
}

/// Downloads and installs the version that was found. On Windows the installer ends this app and starts the new one.
pub async fn install(app: AppHandle) {
    let updates = app.state::<Updates>();
    let Some(update) = updates.found.lock().unwrap().clone() else { return };
    if app.state::<App>().desktop.is_working() { updates.change(&app, |s| s.problem = Some("You can update once the Claude profiles are open again.".into())); return; }
    if !updates.begin(|s| { s.progress = Some(0); s.problem = None; }) { return; }
    app.state::<App>().changed(&app);
    let mut read = 0u64;
    let data = update.download(|count, total| {
        read += count as u64;
        let percent = total.filter(|t| *t > 0).map_or(0, |t| (read * 100 / t).min(100) as u8);
        if updates.status().progress != Some(percent) { updates.change(&app, |s| s.progress = Some(percent)); }
    }, || {}).await;
    let result = match data {
        Ok(data) => {
            updates.change(&app, |s| { s.progress = None; s.installing = true; });
            // The end of this app would leave Claude windows closed, so work on them ends first and none begins.
            let handle = app.clone();
            let _ = tauri::async_runtime::spawn_blocking(move || while !handle.state::<App>().desktop.take() { std::thread::sleep(Duration::from_millis(300)); }).await;
            let result = update.install(data);
            if result.is_err() { app.state::<App>().desktop.release(); }
            result
        }
        Err(error) => Err(error),
    };
    match result {
        // Only macOS and Linux get here.
        Ok(()) => { app.state::<App>().close(); gaugewell_core::tools::leave_appimage(); std::env::set_var(crate::UPDATED, "1"); app.restart() }
        Err(error) => updates.change(&app, |s| { s.progress = None; s.installing = false; s.problem = Some(format!("The update was not installed: {error}")); }),
    }
}
