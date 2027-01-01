use crate::updates::Updates;
use crate::vault::SystemVault;
use chrono::{Local, Utc};
use gaugewell_core::{center::Center, clients::Kind, engine::{Engine, Reading}, pace, paths::Paths};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::Duration;
use tauri::{AppHandle, Emitter, Manager};

/// What the user chose. Account names and hidden accounts are kept by email or account id.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Settings {
    pub period: String,
    pub chart_days: u32,
    pub shows_chart: bool,
    pub sorts_by_use: bool,
    pub names: BTreeMap<String, String>,
    pub hidden: Vec<String>,
    pub knows_tray: bool,
    pub looks_for_updates: bool,
    /// The version whose start the user has seen. Empty before the first one that kept it.
    pub last_version: String,
}

impl Default for Settings {
    fn default() -> Self {
        Settings { period: "today".into(), chart_days: 14, shows_chart: true, sorts_by_use: false, names: BTreeMap::new(), hidden: vec![], knows_tray: false, looks_for_updates: true, last_version: String::new() }
    }
}

pub struct App {
    pub center: Center,
    engine: Mutex<Engine>,
    reading: Mutex<Option<Reading>>,
    settings: Mutex<Settings>,
    /// Why the settings could not be read. They are not saved then.
    settings_problem: Option<String>,
    settings_file: PathBuf,
    scanning: AtomicBool,
    reading_limits: AtomicBool,
    scanned_at: Mutex<f64>,
}

/// Lets go of a flag however the work ends.
struct Busy<'a>(&'a AtomicBool);
impl<'a> Busy<'a> { fn take(flag: &'a AtomicBool) -> Option<Busy<'a>> { (!flag.swap(true, Ordering::SeqCst)).then_some(Busy(flag)) } }
impl Drop for Busy<'_> { fn drop(&mut self) { self.0.store(false, Ordering::SeqCst); } }

impl App {
    pub fn new(paths: Paths) -> App {
        let settings_file = paths.data.join("settings.json");
        let (settings, settings_problem) = match std::fs::read(&settings_file) {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => (Settings::default(), None),
            Err(error) => (Settings::default(), Some(error.to_string())),
            Ok(data) => serde_json::from_slice(&data).map_or_else(|e| (Settings::default(), Some(e.to_string())), |s| (s, None)),
        };
        App {
            center: Center::new(paths.clone(), Box::new(SystemVault)), engine: Mutex::new(Engine::new(paths)), reading: Mutex::new(None),
            settings: Mutex::new(settings), settings_problem, settings_file, scanning: AtomicBool::new(false), reading_limits: AtomicBool::new(false), scanned_at: Mutex::new(0.0),
        }
    }

    /// The first start, or the first one of a new version.
    pub fn wants_attention(&self) -> bool {
        let settings = self.settings.lock().unwrap();
        !settings.knows_tray || (!settings.last_version.is_empty() && settings.last_version != env!("CARGO_PKG_VERSION"))
    }

    /// Before the app ends: a waiting sign-in is ended and the history is written.
    pub fn close(&self) { self.center.close(); self.save(); }

    pub fn set_settings(&self, settings: Settings) -> Result<(), String> {
        if let Some(problem) = &self.settings_problem { return Err(format!("The settings could not be read and were left as they are: {problem}")); }
        let data = serde_json::to_vec_pretty(&settings).map_err(|e| e.to_string())?;
        *self.settings.lock().unwrap() = settings;
        gaugewell_core::save_file(&self.settings_file, &data).map_err(|e| format!("The settings could not be saved: {e}"))
    }

    /// Reads new records every minute, and the limits that are due.
    pub fn start(app: AppHandle) {
        std::thread::spawn(move || { app.state::<App>().center.clean(); loop { App::refresh(&app, false); App::look_for_updates(&app); std::thread::sleep(Duration::from_secs(60)); } });
    }

    fn look_for_updates(app: &AppHandle) {
        // An installation from before this setting remembers its version from now on.
        let settings = app.state::<App>().settings.lock().unwrap().clone();
        if settings.knows_tray && settings.last_version.is_empty() {
            let _ = app.state::<App>().set_settings(Settings { last_version: env!("CARGO_PKG_VERSION").into(), ..settings.clone() });
        }
        if settings.looks_for_updates && app.state::<Updates>().is_due() { tauri::async_runtime::spawn(crate::updates::look(app.clone(), false)); }
    }

    pub fn refresh(app: &AppHandle, force: bool) {
        let handle = app.clone();
        std::thread::spawn(move || {
            let state = handle.state::<App>();
            let Some(_busy) = Busy::take(&state.reading_limits) else { return };
            state.center.refresh(force, Utc::now());
            drop(_busy);
            state.changed(&handle);
        });
        let handle = app.clone();
        std::thread::spawn(move || {
            let state = handle.state::<App>();
            let Some(busy) = Busy::take(&state.scanning) else { return };
            state.changed(&handle);
            // A signed-in account gives its use that carries no email to its email.
            let known: HashMap<String, String> = state.center.list().into_iter().filter(|a| a.kind == Kind::Claude).filter_map(|a| Some((a.account_id?, a.name))).collect();
            let reading = state.engine.lock().unwrap().scan(&known, &Local::now());
            state.move_names(&reading.emails);
            *state.reading.lock().unwrap() = Some(reading);
            *state.scanned_at.lock().unwrap() = Utc::now().timestamp() as f64;
            drop(busy);
            state.changed(&handle);
        });
    }

    /// What was chosen while only the account id was known follows the account to its email.
    fn move_names(&self, emails: &HashMap<String, String>) {
        let old = self.settings.lock().unwrap().clone();
        let new = moved(old.clone(), emails);
        if new != old { let _ = self.set_settings(new); }
    }

    pub fn save(&self) { if let Ok(mut engine) = self.engine.lock() { let _ = engine.save(); } }

    pub fn changed(&self, app: &AppHandle) {
        let _ = app.emit("changed", ());
        if let Some(tray) = app.tray_by_id("tray") { let _ = tray.set_tooltip(Some(self.tooltip())); }
    }

    fn tooltip(&self) -> String {
        let (hidden, now) = (self.settings.lock().unwrap().hidden.clone(), Utc::now().timestamp() as f64);
        let total: Option<i64> = self.reading.lock().unwrap().as_ref().map(|r| r.summary.periods.get("today").into_iter().flatten().filter(|(name, _)| !hidden.contains(name)).map(|(_, a)| a.tokens.total()).sum());
        let left = self.center.list().iter().filter(|a| !hidden.contains(&a.name)).filter_map(|a| a.limits.as_ref())
            // A limit that has reset since the reading says nothing about now.
            .flat_map(|l| l.windows.iter().filter(move |w| w.resets_at.unwrap_or(l.read_at + w.duration.unwrap_or(f64::INFINITY)) > now)).map(|w| (100.0 - w.used).clamp(0.0, 100.0)).reduce(f64::min);
        let mut text = total.map_or("Gaugewell".into(), |t| format!("Gaugewell: {} tokens today", short(t)));
        if let Some(left) = left { text += &format!("\nLowest limit: {}% left", left.floor()); }
        text
    }

    pub fn snapshot(&self) -> Value {
        let now = Utc::now().timestamp() as f64;
        let linked: Vec<Value> = self.center.list().into_iter().map(|account| {
            let fast: Vec<bool> = account.limits.iter().flat_map(|l| &l.windows).map(|w| matches!((w.resets_at, w.duration), (Some(r), Some(d)) if pace::is_fast(w.used, r, d, now))).collect();
            let mut value = json!(account);
            value["fast"] = json!(fast);
            value["title"] = json!(account.kind.title());
            value["usesKey"] = json!(account.kind.uses_key());
            value
        }).collect();
        let reading = self.reading.lock().unwrap();
        let problems: Vec<String> = [reading.as_ref().and_then(|r| r.problem.clone()), self.center.problem(), self.settings_problem.as_ref().map(|p| format!("The settings could not be read: {p}"))].into_iter().flatten().collect();
        json!({
            "version": env!("CARGO_PKG_VERSION"), "now": now, "today": Local::now().date_naive(), "summary": reading.as_ref().map(|r| &r.summary), "linked": linked,
            "settings": &*self.settings.lock().unwrap(), "scanning": self.scanning.load(Ordering::SeqCst), "scannedAt": *self.scanned_at.lock().unwrap(), "problems": problems,
        })
    }
}

fn moved(mut settings: Settings, emails: &HashMap<String, String>) -> Settings {
    for (id, email) in emails {
        if let Some(name) = settings.names.remove(id) { settings.names.entry(email.clone()).or_insert(name); }
        if settings.hidden.contains(id) {
            settings.hidden.retain(|a| a != id && a != email);
            settings.hidden.push(email.clone());
        }
    }
    settings
}

/// "12.3K", "349M", "1.27B".
fn short(count: i64) -> String {
    let value = count as f64;
    let (number, digits, unit) = match value {
        v if v < 1_000.0 => return count.to_string(),
        v if v < 999_500.0 => (v / 1e3, usize::from(v < 99_950.0), "K"),
        v if v < 999_500_000.0 => (v / 1e6, usize::from(v < 99_950_000.0), "M"),
        v => (v / 1e9, 2, "B"),
    };
    let text = format!("{number:.digits$}");
    let text = if text.contains('.') { text.trim_end_matches('0').trim_end_matches('.') } else { &text };
    format!("{text}{unit}")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn choices_follow_an_account_to_its_email() {
        let old = Settings { names: [("id".into(), "Work".into())].into(), hidden: vec!["id".into(), "x".into()], ..Settings::default() };
        let new = moved(old, &[("id".to_string(), "a@b.c".to_string())].into());
        assert_eq!((new.names["a@b.c"].as_str(), new.names.len(), new.hidden), ("Work", 1, vec!["x".to_string(), "a@b.c".to_string()]));
    }

    #[test]
    fn the_tooltip_works_without_a_history() {
        let folder = std::env::temp_dir().join(format!("gaugewell-tooltip-{}", std::process::id()));
        let app = App::new(Paths::under(&folder));
        *app.reading.lock().unwrap() = Some(Reading { summary: Default::default(), emails: HashMap::new(), problem: Some("unreadable".into()) });
        assert!(app.tooltip().starts_with("Gaugewell: 0 tokens") && !app.reading.is_poisoned());
    }

    #[test]
    fn counts_are_shortened() {
        for (count, text) in [(999, "999"), (1_000, "1K"), (12_340, "12.3K"), (100_000, "100K"), (999_499, "999K"), (999_500, "1M"), (349_000_000, "349M"), (1_270_000_000, "1.27B")] { assert_eq!(super::short(count), text); }
    }
}
