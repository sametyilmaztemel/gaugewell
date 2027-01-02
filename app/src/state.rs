use crate::desktop::Desktop;
use crate::updates::Updates;
use crate::vault::SystemVault;
use chrono::{Local, Utc};
use gaugewell_core::{center::{Account, Center}, clients::{Kind, Limits}, engine::{Engine, Reading}, pace, paths::Paths, server::{self, Archive, Credit, History, Status}, trail::{Owner, Trails}, transcript, Tokens};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter, Manager};

/// Between two reads of the server.
const SERVER_INTERVAL: Duration = Duration::from_secs(300);

/// What the user chose, and what was learned about accounts. Accounts are named by email, or by id while that is unknown.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Settings {
    pub period: String,
    pub chart_days: u32,
    /// The limit in the chart. Empty shows tokens.
    pub chart_limit: String,
    pub shows_chart: bool,
    pub shows_providers: bool,
    pub shows_profiles: bool,
    pub sorts_by_use: bool,
    /// Beside the icon on macOS: "today", "week", "month", "limit" or "none".
    pub menu_bar: String,
    pub names: BTreeMap<String, String>,
    pub hidden: Vec<String>,
    pub knows_tray: bool,
    pub looks_for_updates: bool,
    /// Installs a newer version without a click, when nobody is using the panel.
    pub installs_updates: bool,
    /// The newer version that a notification has named.
    pub announced_version: String,
    /// The version that is being installed without a click. Its first start stays in the background.
    pub quiet_update: String,
    /// The version whose start the user has seen. Empty before the first one that kept it.
    pub last_version: String,
    /// The SSH host of the worker accounts. Empty turns that part off.
    pub server_host: String,
    /// The API credit per host, as the user entered it.
    pub credits: BTreeMap<String, Credit>,
    /// Gives closed Claude Desktop profiles the SSH hosts of the main one.
    pub syncs_ssh: bool,
    /// Email by account id, kept after a sign-out: use that names only the id must stay with its account.
    pub known_emails: HashMap<String, String>,
    /// Emails entered by hand for accounts that nothing else names.
    pub typed_emails: HashMap<String, String>,
    /// The account each profile was last seen with.
    pub profile_accounts: BTreeMap<u32, String>,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            period: "today".into(), chart_days: 14, chart_limit: String::new(), shows_chart: true, shows_providers: true, shows_profiles: true, sorts_by_use: false, menu_bar: "today".into(), names: BTreeMap::new(), hidden: vec![],
            knows_tray: false, looks_for_updates: true, installs_updates: false, announced_version: String::new(), quiet_update: String::new(), last_version: String::new(), server_host: String::new(), credits: BTreeMap::new(), syncs_ssh: false,
            known_emails: HashMap::new(), typed_emails: HashMap::new(), profile_accounts: BTreeMap::new(),
        }
    }
}

#[derive(Default)]
struct Server { status: Option<Status>, problem: Option<String>, read_at: Option<Instant>, archive: Archive, archive_problem: Option<String>, can_save: bool }

/// Limits over time, and why they could not be read or saved.
#[derive(Default)]
struct Past { trails: Trails, problem: Option<String>, can_save: bool }

pub struct App {
    pub center: Center,
    pub desktop: Desktop,
    engine: Mutex<Engine>,
    reading: Mutex<Option<Reading>>,
    settings: Mutex<Settings>,
    /// Why the settings could not be read. They are not saved then.
    settings_problem: Option<String>,
    settings_file: PathBuf,
    server: Mutex<Server>,
    server_file: PathBuf,
    past: Mutex<Past>,
    past_file: PathBuf,
    scanning: AtomicBool,
    /// Something changed that a scan already under way does not know.
    scans_again: AtomicBool,
    reading_limits: AtomicBool,
    reading_server: AtomicBool,
    scanned_at: Mutex<f64>,
}

/// Lets go of a flag however the work ends.
struct Busy<'a>(&'a AtomicBool);
impl<'a> Busy<'a> { fn take(flag: &'a AtomicBool) -> Option<Busy<'a>> { (!flag.swap(true, Ordering::SeqCst)).then_some(Busy(flag)) } }
impl Drop for Busy<'_> { fn drop(&mut self) { self.0.store(false, Ordering::SeqCst); } }

fn now() -> f64 { Utc::now().timestamp() as f64 }

impl App {
    pub fn new(paths: Paths) -> App {
        let settings_file = paths.data.join("settings.json");
        let (settings, settings_problem) = match std::fs::read(&settings_file) {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => (Settings::default(), None),
            Err(error) => (Settings::default(), Some(error.to_string())),
            Ok(data) => serde_json::from_slice(&data).map_or_else(|e| (Settings::default(), Some(e.to_string())), |s| (s, None)),
        };
        let server_file = paths.data.join("servers.json");
        let mut server = Server { can_save: true, ..Server::default() };
        match Archive::load(&server_file) {
            Ok(archive) => server.archive = archive,
            Err(error) => { server.can_save = false; server.archive_problem = Some(format!("The server history could not be read and was left as it is: {error}")); }
        }
        let past_file = paths.data.join("limits.json");
        let past = match Trails::load(&past_file) {
            Ok(trails) => Past { trails, problem: None, can_save: true },
            Err(error) => Past { problem: Some(format!("The history of limits could not be read and was left as it is: {error}")), ..Past::default() },
        };
        App {
            center: Center::new(paths.clone(), Box::new(SystemVault)), desktop: Desktop::new(&paths), engine: Mutex::new(Engine::new(paths)), reading: Mutex::new(None),
            settings: Mutex::new(settings), settings_problem, settings_file, server: Mutex::new(server), server_file, past: Mutex::new(past), past_file,
            scanning: AtomicBool::new(false), scans_again: AtomicBool::new(false), reading_limits: AtomicBool::new(false), reading_server: AtomicBool::new(false), scanned_at: Mutex::new(0.0),
        }
    }

    // Settings

    pub fn settings(&self) -> Settings { self.settings.lock().unwrap().clone() }

    /// Changes some settings and saves them all. The lock is held until they are on the disk, so that two changes cannot undo each other.
    pub fn change_settings(&self, edit: impl FnOnce(&mut Settings)) -> Result<(), String> {
        let mut settings = self.settings.lock().unwrap();
        let old = settings.clone();
        edit(&mut settings);
        if *settings == old { return Ok(()); }
        if let Some(problem) = &self.settings_problem { return Err(format!("The settings could not be read and were left as they are: {problem}")); }
        let data = serde_json::to_vec_pretty(&*settings).map_err(|e| e.to_string())?;
        gaugewell_core::save_file(&self.settings_file, &data).map_err(|e| format!("The settings could not be saved: {e}"))
    }

    /// The panel sends only what the user changed.
    pub fn merge_settings(&self, part: Value) -> Result<(), String> {
        let Value::Object(part) = part else { return Err("The settings were not understood".into()) };
        let mut all = json!(self.settings());
        for (key, value) in part {
            // The rest is the app's own business.
            if !["period", "chartDays", "chartLimit", "showsChart", "showsProviders", "showsProfiles", "sortsByUse", "menuBar", "names", "hidden", "knowsTray", "looksForUpdates", "installsUpdates", "lastVersion", "syncsSsh"].contains(&key.as_str()) { continue; }
            all[key] = value;
        }
        let new: Settings = serde_json::from_value(all).map_err(|e| e.to_string())?;
        self.change_settings(|s| {
            // Anything learned in between stays.
            let learned = s.clone();
            *s = Settings { announced_version: learned.announced_version, quiet_update: learned.quiet_update, server_host: learned.server_host, credits: learned.credits, known_emails: learned.known_emails, typed_emails: learned.typed_emails, profile_accounts: learned.profile_accounts, ..new };
        })
    }

    /// An email entered for an account that nothing names yet. It also corrects one entered before.
    pub fn type_email(&self, account: &str, text: &str) -> Result<(), String> {
        let email = transcript::address(text).ok_or_else(|| format!("This is not an email address: {text}"))?;
        let reading = self.reading.lock().unwrap();
        let emails = reading.as_ref().map(|r| r.emails.clone()).unwrap_or_default();
        drop(reading);
        let settings = self.settings();
        let id = if settings.typed_emails.contains_key(account) || !account.contains('@') { account.to_owned() } else {
            settings.typed_emails.iter().find(|(_, e)| *e == account).map(|(id, _)| id.clone()).ok_or("This account's email is known")?
        };
        // Two ids under one email would add their use together.
        if emails.iter().chain(&settings.known_emails).any(|(other, e)| *other != id && *e == email) { return Err(format!("{email} is already another account.")); }
        self.change_settings(|s| {
            s.typed_emails.insert(id, email.clone());
            *s = moved(s.clone(), &HashMap::from([(account.to_owned(), email)]));
        })
    }

    /// The first start, or the first one of a new version.
    pub fn wants_attention(&self) -> bool {
        let settings = self.settings.lock().unwrap();
        !settings.knows_tray || (!settings.last_version.is_empty() && settings.last_version != env!("CARGO_PKG_VERSION"))
    }

    /// Whether this is the first start after an update that nobody clicked for. It counts as seen.
    pub fn was_updated_quietly(&self) -> bool {
        let before = self.settings().quiet_update;
        if before.is_empty() { return false; }
        let worked = before == env!("CARGO_PKG_VERSION");
        let _ = self.change_settings(|s| { s.quiet_update.clear(); if worked { s.last_version = before; } });
        worked
    }

    /// Before the app ends: a waiting sign-in is ended and the history is written.
    pub fn close(&self) {
        self.center.close();
        // A scan under way holds the history. Nothing is lost without this: the records are read again.
        if self.reading.lock().unwrap().is_none() { return; }
        for _ in 0..20 {
            if let Ok(mut engine) = self.engine.try_lock() { let _ = engine.save(); return; }
            std::thread::sleep(Duration::from_millis(100));
        }
    }

    // Reading

    /// Reads new records every minute, and the limits that are due.
    pub fn start(app: AppHandle) {
        std::thread::spawn(move || {
            app.state::<App>().center.clean();
            loop { App::refresh(&app, false); App::look_for_updates(&app); std::thread::sleep(Duration::from_secs(60)); }
        });
    }

    fn look_for_updates(app: &AppHandle) {
        let settings = app.state::<App>().settings();
        // An installation from before this setting remembers its version from now on.
        if settings.knows_tray && settings.last_version.is_empty() {
            let _ = app.state::<App>().change_settings(|s| s.last_version = env!("CARGO_PKG_VERSION").into());
        }
        if settings.looks_for_updates && app.state::<Updates>().is_due() { tauri::async_runtime::spawn(crate::updates::look(app.clone(), false)); }
        crate::updates::install_quietly(app);
    }

    pub fn refresh(app: &AppHandle, force: bool) {
        let handle = app.clone();
        std::thread::spawn(move || {
            let state = handle.state::<App>();
            let Some(busy) = Busy::take(&state.reading_limits) else { return };
            state.center.refresh(force, Utc::now());
            state.keep_limits();
            drop(busy);
            state.changed(&handle);
        });
        let handle = app.clone();
        std::thread::spawn(move || {
            let state = handle.state::<App>();
            if state.read_server(force) { state.keep_limits(); state.changed(&handle); }
        });
        App::scan(app);
    }

    /// Scans now, or once more after the scan that is under way.
    pub fn rescan(app: &AppHandle) { app.state::<App>().scans_again.store(true, Ordering::SeqCst); App::scan(app); }

    pub fn scan(app: &AppHandle) {
        let handle = app.clone();
        std::thread::spawn(move || {
            let state = handle.state::<App>();
            let Some(busy) = Busy::take(&state.scanning) else { return };
            state.scans_again.store(false, Ordering::SeqCst);
            state.changed(&handle);
            // A signed-in account gives its use that carries no email to its email, also after it is signed out.
            let linked: HashMap<String, String> = state.center.list().into_iter().filter(|a| a.kind == Kind::Claude).filter_map(|a| Some((a.account_id?, a.name))).collect();
            let _ = state.change_settings(|s| s.known_emails.extend(linked));
            let settings = state.settings();
            let reading = state.engine.lock().unwrap().scan(&settings.known_emails, &settings.typed_emails, &Local::now());
            state.desktop.look(settings.syncs_ssh);
            let accounts = state.desktop.accounts();
            let _ = state.change_settings(|s| learn(s, &reading, &settings.typed_emails, &accounts));
            *state.reading.lock().unwrap() = Some(reading);
            state.keep_limits();
            *state.scanned_at.lock().unwrap() = now();
            drop(busy);
            state.changed(&handle);
            if state.scans_again.load(Ordering::SeqCst) { App::scan(&handle); }
        });
    }

    /// Adds what was read to the limits over time. Doing it twice changes nothing.
    fn keep_limits(&self) {
        let emails = self.emails(self.reading.lock().unwrap().as_ref());
        let mut read: Vec<(Owner, Option<String>, Limits)> = vec![];
        // What Claude Desktop noted reaches back before this app.
        for (id, history) in self.desktop.history() {
            let Some(email) = emails.get(&id) else { continue };
            read.extend(history.into_iter().map(|(part, limits)| (Owner { kind: Kind::Claude, account: email.clone(), part }, None, limits)));
        }
        // An account from an earlier version learns its organization's id with its next reading, which is soon enough.
        let linked = self.center.list().into_iter().filter(|a| a.kind != Kind::Claude || a.organization_id.is_some() || a.organization.is_none());
        read.extend(linked.filter_map(|a| Some((owner(&a), None, a.limits?))));
        let server = self.server.lock().unwrap();
        if let Some(status) = &server.status {
            let host = self.settings().server_host;
            read.extend(status.all_limits().into_iter().map(|(account, limits)| (Owner { kind: Kind::Claude, account, part: None }, Some(host.clone()), limits)));
        }
        drop(server);
        let mut past = self.past.lock().unwrap();
        let now = Local::now();
        let is_new = read.iter().fold(false, |is_new, (owner, host, limits)| past.trails.add(owner, host.as_deref(), limits, &now) | is_new);
        // One that failed is tried again with the next reading.
        if past.can_save && (is_new || past.problem.is_some()) {
            past.problem = past.trails.save(&self.past_file).err().map(|e| format!("The history of limits could not be saved: {e}"));
        }
    }

    /// The limits of the accounts that the panel shows. Those of a server stay after an account has left it, like its tokens do.
    fn limit_days(&self, settings: &Settings, emails: &HashMap<String, String>) -> Vec<Value> {
        let linked: Vec<(Owner, Option<String>)> = self.center.list().into_iter().map(|a| (owner(&a), a.organization.clone().or(a.limits.and_then(|l| l.plan)))).collect();
        let profiles: Vec<String> = self.desktop.accounts().into_iter().filter_map(|(_, id)| emails.get(&id).cloned()).collect();
        let mut shown = self.past.lock().unwrap().trails.view(&Local::now(), |owner, host| {
            if host.is_some_and(|h| h == settings.server_host) { return true; }
            let is_here = linked.iter().any(|(l, _)| l == owner || l.kind == owner.kind && l.account == owner.account && match l.kind {
                Kind::Claude => l.part.is_none() || owner.part.is_none(),
                // The time on an earlier plan. Without an email the name says nothing about whose it was.
                Kind::Codex => l.account.contains('@'),
                _ => false,
            }) || owner.kind == Kind::Claude && profiles.contains(&owner.account);
            is_here && !(owner.kind == Kind::Claude && settings.hidden.contains(&owner.account))
        });
        // What the part is called, for accounts that have several. The ones that are signed in now come first.
        for limit in &mut shown {
            let now = linked.iter().find(|(l, _)| json!(l.kind) == limit["kind"] && json!(l.account) == limit["account"] && json!(l.part) == limit["part"]);
            let name = now.and_then(|(_, name)| name.clone()).or_else(|| if limit["kind"] == json!(Kind::Codex) { limit["part"].as_str().map(Into::into) } else { None });
            (limit["partName"], limit["isLinked"]) = (json!(name), json!(now.is_some()));
        }
        shown.sort_by_key(|l| l["isLinked"] != true);
        shown
    }

    /// Email by account id, as the panel names the accounts.
    fn emails(&self, reading: Option<&Reading>) -> HashMap<String, String> {
        let mut emails = self.settings().known_emails;
        emails.extend(reading.map(|r| r.emails.clone()).unwrap_or_default());
        emails
    }

    // Server

    fn history(&self, server: &Server) -> History { server.archive.hosts.get(&self.settings.lock().unwrap().server_host).cloned().unwrap_or_default() }

    /// Keeps the last answer when the server cannot be reached. Returns whether anything was done.
    fn read_server(&self, force: bool) -> bool {
        let host = self.settings().server_host;
        if host.is_empty() || (!force && self.server.lock().unwrap().read_at.is_some_and(|t| t.elapsed() < SERVER_INTERVAL)) { return false; }
        let Some(_busy) = Busy::take(&self.reading_server) else { return false };
        let _ = self.ask_server(&host);
        true
    }

    fn ask_server(&self, host: &str) -> Result<(), String> {
        let answer = Status::read(host, None);
        let mut server = self.server.lock().unwrap();
        if let Ok(status) = &answer {
            let history = server.archive.hosts.entry(host.to_owned()).or_default();
            let before = history.clone();
            history.merge(status);
            if *history != before && server.can_save {
                server.archive_problem = server.archive.save(&self.server_file).err().map(|e| format!("The server history could not be saved: {e}"));
            }
        }
        // The host may have been changed while this one was answering.
        if self.settings.lock().unwrap().server_host != host { return Err("The server was changed".into()); }
        server.read_at = Some(Instant::now());
        match answer {
            Ok(status) => { server.status = Some(status); server.problem = None; Ok(()) }
            Err(problem) => { server.problem = Some(problem.message.clone()); Err(problem.message) }
        }
    }

    pub fn set_server(&self, text: &str) -> Result<(), String> {
        let host = text.trim();
        if !host.is_empty() && !server::is_valid_host(host) { return Err(format!("This is not an SSH host name: {host}")); }
        if self.settings().server_host == host { return Ok(()); }
        // Held over both, so that no answer of the old host is taken for one of the new.
        let mut server = self.server.lock().unwrap();
        self.change_settings(|s| s.server_host = host.into())?;
        (server.status, server.problem, server.read_at) = (None, None, None);
        Ok(())
    }

    /// Reads the server first, so that what was spent before this moment is not taken off.
    pub fn set_credit(&self, text: &str) -> Result<(), String> {
        let amount = Credit::amount(text).ok_or_else(|| format!("This is not an amount in dollars: {text}"))?;
        let host = self.settings().server_host;
        self.ask_server(&host).map_err(|e| format!("The balance was not saved, because the server could not be read: {e}"))?;
        let server = self.server.lock().unwrap();
        let history = server.archive.hosts.get(&host).cloned().unwrap_or_default();
        let credit = server.status.as_ref().and_then(|s| Credit::new(amount, now(), s, &history))
            .ok_or("The balance was not saved, because the server could not say what the API has spent until now. Try again in a minute.")?;
        drop(server);
        self.change_settings(|s| { s.credits.insert(host, credit); })
    }

    pub fn remove_credit(&self) -> Result<(), String> { self.change_settings(|s| { let host = s.server_host.clone(); s.credits.remove(&host); }) }

    // Showing

    pub fn changed(&self, app: &AppHandle) {
        let _ = app.emit("changed", ());
        crate::mark_tray(app, app.state::<Updates>().status().version.is_some());
        if let Some(tray) = app.tray_by_id("tray") {
            let _ = tray.set_tooltip(Some(self.tooltip()));
            #[cfg(any(target_os = "macos", target_os = "linux"))]
            let _ = tray.set_title(Some(self.menu_bar()));
            #[cfg(target_os = "linux")]
            if let Some(numbers) = app.try_state::<crate::Numbers>() {
                let _ = numbers.0.set_text(self.total("today").map_or("Reading…".into(), |t| format!("{} tokens today", short(t))));
                let _ = numbers.1.set_text(self.lowest_limit().map_or("No limits yet".into(), |left| format!("Lowest limit: {}% left", left.floor())));
            }
        }
    }

    /// Everything that is shown: this computer, the workers and the API. Nothing before the first scan.
    fn total(&self, period: &str) -> Option<i64> {
        let hidden = self.settings().hidden;
        let own = self.reading.lock().unwrap().as_ref()?.summary.periods.get(period).into_iter().flatten().filter(|(name, _)| !hidden.contains(name)).fold(Tokens::default(), |mut all, (_, a)| { all += a.tokens; all });
        let history = self.history(&self.server.lock().unwrap());
        let today = Local::now().date_naive();
        Some(own.total() + history.workers(period, today).total() + history.api(period, today).total())
    }

    fn lowest_limit(&self) -> Option<f64> {
        let (hidden, now) = (self.settings().hidden, now());
        self.center.list().iter().filter(|a| a.kind != Kind::Claude || !hidden.contains(&a.name)).filter_map(|a| a.limits.as_ref()).filter(|l| now - l.read_at < 3600.0)
            // A limit that has reset since the reading says nothing about now.
            .flat_map(|l| l.windows.iter().filter(move |w| w.resets_at.unwrap_or(l.read_at + w.duration.unwrap_or(f64::INFINITY)) > now)).map(|w| (100.0 - w.used).clamp(0.0, 100.0)).reduce(f64::min)
    }

    fn tooltip(&self) -> String {
        let mut text = self.total("today").map_or("Gaugewell".into(), |t| format!("Gaugewell: {} tokens today", short(t)));
        if let Some(left) = self.lowest_limit() { text += &format!("\nLowest limit: {}% left", left.floor()); }
        text
    }

    #[cfg(any(target_os = "macos", target_os = "linux"))]
    fn menu_bar(&self) -> String {
        match self.settings().menu_bar.as_str() {
            "none" => String::new(),
            "limit" => self.lowest_limit().map_or(String::new(), |left| format!("{}%", left.floor())),
            period => self.total(period).map_or(String::new(), short),
        }
    }

    pub fn snapshot(&self) -> Value {
        let now = now();
        let today = Local::now().date_naive();
        let linked: Vec<Value> = self.center.list().into_iter().map(|account| {
            let fast: Vec<bool> = account.limits.iter().flat_map(|l| &l.windows).map(|w| matches!((w.resets_at, w.duration), (Some(r), Some(d)) if pace::is_fast(w.used, r, d, now))).collect();
            let mut value = json!(account);
            value["fast"] = json!(fast);
            value["title"] = json!(account.kind.title());
            value["usesKey"] = json!(account.kind.uses_key());
            value
        }).collect();
        let settings = self.settings();
        let reading = self.reading.lock().unwrap();
        let server = self.server.lock().unwrap();
        let history = server.archive.hosts.get(&settings.server_host).cloned().unwrap_or_default();
        let problems: Vec<String> = [reading.as_ref().and_then(|r| r.problem.clone()), self.center.problem(), self.settings_problem.as_ref().map(|p| format!("The settings could not be read: {p}")), server.archive_problem.clone(), self.past.lock().unwrap().problem.clone()].into_iter().flatten().collect();
        let host = (!settings.server_host.is_empty()).then(|| json!({
            "host": settings.server_host, "status": server.status.as_ref().map(|s| s.view(now)), "problem": server.problem, "periods": history.view(today, server.status.as_ref()), "days": history.chart(today), "hasApi": history.has_api(),
            "credit": settings.credits.get(&settings.server_host).map(|c| json!({"amount": c.amount, "left": c.left(&history), "enteredAt": c.entered_at})),
        }));
        json!({
            "version": env!("CARGO_PKG_VERSION"), "system": std::env::consts::OS, "now": now, "today": today, "summary": reading.as_ref().map(|r| &r.summary), "linked": linked, "limitDays": self.limit_days(&settings, &self.emails(reading.as_ref())), "server": host,
            "desktop": self.desktop.view(reading.as_ref().map(|r| &r.emails)),
            "settings": settings, "scanning": self.scanning.load(Ordering::SeqCst), "scannedAt": *self.scanned_at.lock().unwrap(), "problems": problems,
        })
    }
}

/// Whose limits an account's are. Keys have only a name that the next one may get too, and one email can have several Codex plans.
fn owner(account: &Account) -> Owner {
    let part = match account.kind {
        Kind::Claude => account.organization_id.clone(),
        Kind::Codex => account.organization.clone().or_else(|| account.limits.as_ref()?.plan.clone()),
        _ => Some(account.id.clone()),
    };
    Owner { kind: account.kind, account: account.name.clone(), part }
}

/// What a scan says about accounts: emails that are now certain, and profiles that have changed their account.
/// `typed` are the typed emails that the scan started with.
fn learn(settings: &mut Settings, reading: &Reading, typed_before: &HashMap<String, String>, profiles: &[(u32, String)]) {
    if reading.problem.is_some() && reading.emails.is_empty() { return; }
    settings.known_emails.extend(reading.proven.clone());
    let mut emails = reading.emails.clone();
    // The real email has turned up: what was attached to the typed one follows it.
    settings.typed_emails.retain(|id, typed| {
        // Corrected while the scan ran: its answer still holds the old one.
        if typed_before.get(id) != Some(typed) { emails.remove(id); return true; }
        let Some(real) = emails.get(id).filter(|real| *real != typed).cloned() else { return true };
        if !emails.values().any(|e| e == typed) { emails.insert(typed.clone(), real); }
        false
    });
    *settings = moved(settings.clone(), &emails);
    // Signing a profile in to an account that was hidden brings it back.
    let is_first = settings.profile_accounts.is_empty();
    for (profile, account) in profiles {
        let before = settings.profile_accounts.insert(*profile, account.clone());
        if !is_first && before.as_ref() != Some(account) { settings.hidden.retain(|h| h != account && reading.emails.get(account) != Some(h)); }
    }
}

/// What was chosen while only the account id was known follows the account to its email.
fn moved(mut settings: Settings, emails: &HashMap<String, String>) -> Settings {
    for (id, email) in emails {
        if id == email { continue; }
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

    fn reading(emails: &[(&str, &str)]) -> Reading {
        let emails: HashMap<String, String> = emails.iter().map(|(a, b)| (a.to_string(), b.to_string())).collect();
        Reading { summary: Default::default(), proven: HashMap::new(), emails, problem: None }
    }
    fn app(name: &str) -> (App, PathBuf) {
        let folder = std::env::temp_dir().join(format!("gaugewell-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&folder);
        (App::new(Paths::under(&folder)), folder)
    }

    #[test]
    fn a_quiet_update_is_seen_once() {
        let (app, folder) = app("quiet");
        app.change_settings(|s| { s.knows_tray = true; s.last_version = "0.1.0".into(); s.quiet_update = env!("CARGO_PKG_VERSION").into(); }).unwrap();
        assert_eq!((app.wants_attention(), app.was_updated_quietly(), app.wants_attention(), app.was_updated_quietly()), (true, true, false, false));
        // One that did not install says nothing and is forgotten.
        app.change_settings(|s| s.quiet_update = "99.0.0".into()).unwrap();
        assert!(!app.was_updated_quietly() && app.settings().quiet_update.is_empty());
        // The panel cannot change what the app keeps for itself.
        app.merge_settings(json!({"installsUpdates": true, "announcedVersion": "1", "quietUpdate": "1"})).unwrap();
        let s = app.settings();
        assert_eq!((s.installs_updates, s.announced_version.as_str(), s.quiet_update.as_str()), (true, "", ""));
        let _ = std::fs::remove_dir_all(folder);
    }

    #[test]
    fn an_email_corrected_during_a_scan_stays() {
        let mut s = Settings { typed_emails: [("id".into(), "right@b.c".into())].into(), names: [("right@b.c".into(), "Work".into())].into(), ..Settings::default() };
        learn(&mut s, &reading(&[("id", "wrong@b.c")]), &HashMap::from([("id".to_string(), "wrong@b.c".to_string())]), &[]);
        assert_eq!((s.typed_emails["id"].as_str(), s.names["right@b.c"].as_str()), ("right@b.c", "Work"));
    }

    #[test]
    fn choices_follow_an_account_to_its_email() {
        let mut s = Settings { names: [("id".into(), "Work".into())].into(), hidden: vec!["id".into(), "x".into()], ..Settings::default() };
        let typed = s.typed_emails.clone();
        learn(&mut s, &reading(&[("id", "a@b.c")]), &typed, &[]);
        assert_eq!((s.names["a@b.c"].as_str(), s.names.len(), s.hidden), ("Work", 1, vec!["x".to_string(), "a@b.c".to_string()]));
        // The same for an email that was typed and turned out to be another one.
        let mut s = Settings { names: [("typed@b.c".into(), "Work".into())].into(), typed_emails: [("id".into(), "typed@b.c".into())].into(), ..Settings::default() };
        let typed = s.typed_emails.clone();
        learn(&mut s, &reading(&[("id", "real@b.c")]), &typed, &[]);
        assert_eq!((s.names["real@b.c"].as_str(), s.typed_emails.len()), ("Work", 0));
    }

    #[test]
    fn a_new_sign_in_shows_a_hidden_account() {
        let mut s = Settings { hidden: vec!["a@b.c".into(), "d@e.f".into()], ..Settings::default() };
        let read = reading(&[("one", "a@b.c"), ("two", "d@e.f")]);
        learn(&mut s, &read, &HashMap::new(), &[(1, "one".into())]);
        assert_eq!(s.hidden.len(), 2, "the first look changes nothing");
        learn(&mut s, &read, &HashMap::new(), &[(1, "two".into())]);
        assert_eq!(s.hidden, ["a@b.c"]);
    }

    #[test]
    fn settings_keep_what_the_panel_does_not_send() {
        let (app, folder) = app("settings");
        app.change_settings(|s| { s.server_host = "h".into(); s.known_emails.insert("one".into(), "a@b.c".into()); }).unwrap();
        app.merge_settings(json!({"period": "week", "serverHost": "other", "unknown": 1})).unwrap();
        let read: Settings = serde_json::from_slice(&std::fs::read(folder.join("Gaugewell/settings.json")).unwrap()).unwrap();
        assert_eq!((read.period.as_str(), read.server_host.as_str(), read.known_emails.len()), ("week", "h", 1));
        assert!(app.merge_settings(json!({"chartDays": "x"})).is_err() && app.settings().chart_days == 14);
        app.type_email("11111111-1111-4111-8111-111111111111", "New@Example.com").unwrap();
        assert!(app.type_email("22222222-2222-4222-8222-222222222222", "a@b.c").is_err() && app.type_email("x", "nobody").is_err());
        // It can be corrected, and its account is found by the email it has now.
        app.type_email("new@example.com", "newer@example.com").unwrap();
        assert_eq!(app.settings().typed_emails["11111111-1111-4111-8111-111111111111"], "newer@example.com");
        assert!(app.set_server("-oProxyCommand=x").is_err() && app.set_server(" build-box ").is_ok() && app.settings().server_host == "build-box");
        std::fs::remove_dir_all(folder).unwrap();
    }

    #[test]
    fn noted_limits_are_kept_for_the_accounts_that_are_shown() {
        let (app, folder) = app("limits");
        let now = now();
        let status = json!({"version": 1, "generatedAt": now, "workers": 1, "workerLimit": 1, "paused": false, "accounts": [{"slot": 1, "email": "W@b.c", "needsLogin": false, "limitsRead": true, "loginEnds": null, "running": 0, "usage": {},
            "windows": [{"title": "Week", "used": 60, "resetsAt": null, "seconds": 604800}]}]});
        app.change_settings(|s| s.server_host = "box".into()).unwrap();
        app.server.lock().unwrap().status = Some(Status::parse(&status.to_string()).unwrap());
        app.keep_limits();
        let days = |app: &App| { let emails = app.emails(app.reading.lock().unwrap().as_ref()); app.limit_days(&app.settings(), &emails) };
        let shown = days(&app);
        assert_eq!((shown.len(), shown[0]["account"].as_str(), shown[0]["title"].as_str()), (1, Some("w@b.c"), Some("Week")));
        // Kept across a start, and left out once the server is.
        let again = App::new(Paths::under(&folder));
        assert_eq!(days(&again).len(), 1);
        again.change_settings(|s| s.server_host.clear()).unwrap();
        assert!(days(&again).is_empty());
        let _ = std::fs::remove_dir_all(folder);
    }

    #[test]
    fn an_earlier_plan_stays_and_an_unknown_organization_waits() {
        let folder = std::env::temp_dir().join(format!("gaugewell-plans-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&folder);
        let read = |kind: &str, plan: &str, more: Value| {
            let mut account = json!({"id": "1", "kind": kind, "name": "a@b.c", "organization": null, "accountId": null, "problem": null, "needsLogin": false, "existing": false, "failures": 0, "nextRead": 0.0,
                "limits": {"windows": [{"title": "Week", "used": 50.0, "resetsAt": null, "duration": null}], "amounts": [], "plan": plan, "readAt": now()}});
            account.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
            std::fs::create_dir_all(folder.join("Gaugewell")).unwrap();
            std::fs::write(folder.join("Gaugewell/accounts.json"), json!({"accounts": [account]}).to_string()).unwrap();
            let app = App::new(Paths::under(&folder));
            assert_eq!(app.center.list().len(), 1);
            app.keep_limits();
            app.limit_days(&app.settings(), &HashMap::new())
        };
        read("codex", "Plus", json!({}));
        let shown = read("codex", "Pro", json!({}));
        assert_eq!(shown.iter().map(|l| l["partName"].as_str().unwrap()).collect::<Vec<_>>(), ["Pro", "Plus"]);
        assert!(read("claude", "Max", json!({"organization": "Acme"})).is_empty(), "its organization's id is not known yet");
        assert_eq!(read("claude", "Max", json!({"organization": "Acme", "organizationId": "o"}))[0]["partName"], "Acme");
        let _ = std::fs::remove_dir_all(folder);
    }

    #[test]
    fn notes_of_claude_desktop_follow_a_typed_email() {
        if !gaugewell_core::profiles::is_supported() { return; }
        let (app, folder) = app("notes");
        let profile = folder.join("Desktop profiles/Claude");
        std::fs::create_dir_all(profile.join("claude-code-sessions/one/org")).unwrap();
        std::fs::write(profile.join("config.json"), r#"{"lastKnownAccountUuid":"one"}"#).unwrap();
        std::fs::write(profile.join("plan-usage-history.json"), json!({"samples": [{"t": (now() - 9e4) * 1000.0, "org": "org", "u": {"fh": 12, "sd": 40}}]}).to_string()).unwrap();
        app.desktop.look(false);
        for email in ["typed@b.c", "right@b.c"] {
            *app.reading.lock().unwrap() = Some(reading(&[("one", email)]));
            app.keep_limits();
            let shown = app.limit_days(&app.settings(), &app.emails(app.reading.lock().unwrap().as_ref()));
            assert_eq!(shown.iter().map(|l| l["account"].as_str().unwrap()).collect::<Vec<_>>(), [email, email]);
        }
        let _ = std::fs::remove_dir_all(folder);
    }

    #[test]
    fn the_tooltip_works_without_a_history() {
        let (app, _) = app("tooltip");
        assert_eq!(app.tooltip(), "Gaugewell");
        *app.reading.lock().unwrap() = Some(Reading { problem: Some("unreadable".into()), ..reading(&[]) });
        assert!(app.tooltip().starts_with("Gaugewell: 0 tokens") && !app.reading.is_poisoned());
    }

    #[test]
    fn counts_are_shortened() {
        for (count, text) in [(999, "999"), (1_000, "1K"), (12_340, "12.3K"), (100_000, "100K"), (999_499, "999K"), (999_500, "1M"), (349_000_000, "349M"), (1_270_000_000, "1.27B")] { assert_eq!(short(count), text); }
    }
}
