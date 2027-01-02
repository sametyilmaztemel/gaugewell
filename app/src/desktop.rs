//! The Claude Desktop profiles of this Mac. Elsewhere the list stays empty and the panel leaves the part out.
use gaugewell_core::profiles::{self, Control, Outcome, Profile, Running, Stage, System};
use gaugewell_core::{clients::Limits, paths::Paths};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;

/// Limits with the id of their organization.
type Noted = Vec<(Option<String>, Limits)>;

#[derive(Default)]
struct Seen { profiles: Vec<Profile>, limits: HashMap<u32, Limits>, history: Vec<(String, Noted)>, installed: Option<String>, pending: Option<String>, stage: Option<String>, notice: Option<String>, checking: bool }

pub struct Desktop { support: PathBuf, home: PathBuf, seen: Mutex<Seen>, busy: AtomicBool }

/// The right to touch the windows, let go of however the work ends.
struct Hold<'a>(&'a Desktop);
impl Drop for Hold<'_> { fn drop(&mut self) { self.0.seen.lock().unwrap().stage = None; self.0.release(); } }

const BUSY: &str = "Claude is being closed or opened right now, or Gaugewell is being updated. Try again in a moment.";

/// This Mac, for the control of the profiles.
struct Mac(Vec<Profile>);
impl System for Mac {
    fn running(&self) -> Running { profiles::running(&self.0) }
    fn quit(&self, pid: i32) {
        #[cfg(target_os = "macos")]
        if let Some(app) = objc2_app_kit::NSRunningApplication::runningApplicationWithProcessIdentifier(pid) { app.terminate(); }
        #[cfg(not(target_os = "macos"))]
        let _ = pid;
    }
    fn installed(&self) -> Option<String> { profiles::installed() }
    fn open(&self, id: u32) -> bool { self.0.iter().find(|p| p.id == id).is_some_and(profiles::open) }
    fn pause(&self, seconds: u64) { std::thread::sleep(std::time::Duration::from_secs(seconds)); }
}

fn labels(ids: &[u32]) -> String { ids.iter().map(|id| if *id == 1 { "Main".into() } else { format!("Account{id}") }).collect::<Vec<_>>().join(", ") }

fn sentence((outcome, unopened): (Outcome, Vec<u32>), success: String) -> String {
    let text = match outcome {
        Outcome::Done => success,
        Outcome::StillOpen(ids) => format!("Not updated, because this has not closed yet: {}. If it closes after you answer its question, open it again here.", labels(&ids)),
        Outcome::NotInstalled => "The update was not installed. Try again once Claude has downloaded it again.".into(),
        Outcome::Changed => "Another profile was opened in the meantime, so nothing was closed. Check the list and try again.".into(),
    };
    if unopened.is_empty() { text } else { format!("{text} These closed but did not reopen, so open them yourself: {}.", labels(&unopened)) }
}

impl Desktop {
    pub fn new(paths: &Paths) -> Desktop {
        Desktop { support: paths.desktop_parents.first().cloned().unwrap_or_default(), home: paths.home.clone(), seen: Mutex::default(), busy: AtomicBool::new(false) }
    }

    /// Whether Claude windows are being closed or reopened right now. The app must not quit then: closed profiles would never come back.
    pub fn is_working(&self) -> bool { self.seen.lock().unwrap().stage.is_some() }

    /// Takes the windows for one piece of work. An update of Gaugewell takes them too, because it ends the app.
    pub fn take(&self) -> bool { !self.busy.swap(true, Ordering::SeqCst) }
    pub fn release(&self) { self.busy.store(false, Ordering::SeqCst); }

    fn hold(&self, stage: String, changed: &dyn Fn()) -> Result<Hold<'_>, String> {
        if !self.take() { return Err(BUSY.into()); }
        let hold = Hold(self);
        { let mut seen = self.seen.lock().unwrap(); (seen.stage, seen.notice) = (Some(stage), None); }
        changed();
        Ok(hold)
    }

    /// Looks at the profiles, and keeps the SSH hosts of closed ones up to date when that is wanted.
    pub fn look(&self, syncs_ssh: bool) {
        if !profiles::is_supported() { return; }
        let mut list = profiles::list(&self.support);
        let running = profiles::running(&list);
        for profile in &mut list {
            profile.running = running.contains_key(&profile.id);
            profile.version = running.get(&profile.id).and_then(|pids| profiles::version(profile, pids));
        }
        let problem = if syncs_ssh && !self.busy.load(Ordering::SeqCst) { profiles::sync_ssh(&list, &running).err() } else { None };
        let limits = list.iter().filter_map(|p| Some((p.id, profiles::noted_limits(p)?))).collect();
        let history = list.iter().filter_map(|p| Some((p.account_id.clone()?, profiles::noted_history(p)))).collect();
        // With every profile closed the update is installing itself.
        let (installed, pending) = (profiles::installed(), if running.is_empty() { None } else { profiles::pending(&self.home) });
        let mut seen = self.seen.lock().unwrap();
        (seen.profiles, seen.limits, seen.history, seen.installed, seen.pending) = (list, limits, history, installed, pending);
        if let Some(problem) = problem { seen.notice = Some(problem.message); }
    }

    /// The account id of each profile.
    pub fn accounts(&self) -> Vec<(u32, String)> { self.seen.lock().unwrap().profiles.iter().filter_map(|p| Some((p.id, p.account_id.clone()?))).collect() }

    /// All limits that Claude Desktop noted, by account id.
    pub fn history(&self) -> Vec<(String, Noted)> { self.seen.lock().unwrap().history.clone() }

    pub fn view(&self, emails: Option<&HashMap<String, String>>) -> Option<Value> {
        let seen = self.seen.lock().unwrap();
        if seen.installed.is_none() && seen.profiles.is_empty() { return None; }
        let list: Vec<Value> = seen.profiles.iter().map(|profile| {
            let mut value = json!(profile);
            value["account"] = json!(profile.account_id.as_ref().map(|id| emails.and_then(|e| e.get(id)).unwrap_or(id)));
            value["needsRestart"] = json!(seen.needs_restart(profile));
            value["limits"] = json!(seen.limits.get(&profile.id));
            value
        }).collect();
        Some(json!({"profiles": list, "installed": seen.installed, "pending": seen.pending, "stage": seen.stage, "notice": seen.notice, "checking": seen.checking}))
    }

    pub fn dismiss(&self) { self.seen.lock().unwrap().notice = None; }

    fn find(&self, id: u32) -> Result<Profile, String> { self.seen.lock().unwrap().profiles.iter().find(|p| p.id == id).cloned().ok_or_else(|| "This profile is gone".into()) }

    /// Runs one piece of work on the windows at a time, and shows its stage.
    fn work(&self, start: String, changed: &dyn Fn(), action: impl FnOnce(&Control<Mac>, &dyn Fn(Stage)) -> Option<String>) -> Result<(), String> {
        let _hold = self.hold(start, changed)?;
        let list = self.seen.lock().unwrap().profiles.clone();
        let notice = action(&Control(Mac(list)), &|stage| {
            self.seen.lock().unwrap().stage = Some(match stage { Stage::Closing => "Closing Claude…", Stage::Installing => "Installing the update…", Stage::Reopening => "Reopening the profiles…" }.into());
            changed();
        });
        self.seen.lock().unwrap().notice = notice;
        Ok(())
    }

    pub fn open(&self, id: u32, syncs_ssh: bool, changed: &dyn Fn()) -> Result<(), String> {
        let profile = self.find(id)?;
        let _hold = self.hold(format!("Opening {}…", profile.label), changed)?;
        self.start(&profile, syncs_ssh)
    }

    fn start(&self, profile: &Profile, syncs_ssh: bool) -> Result<(), String> {
        let list = profiles::list(&self.support);
        let running = profiles::running(&list);
        // A second start of the same folder would damage it.
        if running.contains_key(&profile.id) { return Ok(()); }
        // The main profile is where the hosts come from, and where they can be repaired.
        if syncs_ssh && profile.id > 1 { profiles::sync_ssh(&list, &running).map_err(|e| e.message)?; }
        if !profiles::open(profile) { return Err(format!("{} could not be opened", profile.label)); }
        // Until the window's process is there, another click would start it twice.
        for _ in 0..20 {
            if profiles::running(&list).contains_key(&profile.id) { break; }
            std::thread::sleep(std::time::Duration::from_millis(500));
        }
        Ok(())
    }

    pub fn close(&self, id: u32, changed: &dyn Fn()) -> Result<(), String> {
        let profile = self.find(id)?;
        self.work(format!("Closing {}…", profile.label), changed, |control, _| (!control.close(&[id]).is_empty()).then(|| format!("{} has not closed yet. Its window may be asking you something.", profile.label)))
    }

    /// Restarts one profile when that is enough. A downloaded update needs every profile closed.
    pub fn update(&self, id: u32, agreed: &[u32], changed: &dyn Fn()) -> Result<(), String> {
        let profile = self.find(id)?;
        let (pending, restart) = { let seen = self.seen.lock().unwrap(); (seen.pending.clone(), seen.needs_restart(&profile)) };
        match pending.filter(|_| !restart) {
            None => self.work(format!("Reopening {}…", profile.label), changed, |control, report| Some(sentence(control.restart(id, report), format!("Restarted {}.", profile.label)))),
            Some(version) => self.work("Closing the Claude windows…".into(), changed, |control, report| Some(sentence(control.update(&version, agreed, report), format!("Installed Claude {version}.")))),
        }
    }

    /// Makes one more profile and opens it, so that another account can sign in there.
    pub fn create(&self, syncs_ssh: bool, changed: &dyn Fn()) -> Result<String, String> {
        if !profiles::is_supported() || profiles::installed().is_none() { return Err("The Claude app is not installed".into()); }
        let _hold = self.hold("Opening a new profile…".into(), changed)?;
        if syncs_ssh {
            // Hosts that cannot be read stop this before there is a folder.
            let list = profiles::list(&self.support);
            profiles::sync_ssh(&list, &profiles::running(&list)).map_err(|e| e.message)?;
        }
        let profile = profiles::create(&self.support).map_err(|e| e.message)?;
        self.seen.lock().unwrap().profiles.push(profile.clone());
        self.start(&profile, syncs_ssh)?;
        Ok(format!("{} is open. Sign in there with the other account.", profile.label))
    }

    pub fn check(&self, changed: &dyn Fn()) {
        { let mut seen = self.seen.lock().unwrap(); if seen.checking { return; } (seen.checking, seen.notice) = (true, None); }
        changed();
        let latest = profiles::latest();
        let mut seen = self.seen.lock().unwrap();
        let newer = |a: &str, b: &str| profiles::compare(a, b) == std::cmp::Ordering::Greater;
        seen.notice = Some(match (latest, &seen.installed, &seen.pending) {
            (Err(problem), _, _) => problem.message,
            (Ok(latest), Some(installed), _) if !newer(&latest, installed) => format!("Claude is up to date: {installed}."),
            (Ok(latest), _, Some(pending)) if newer(&latest, pending) => format!("Claude {latest} is out. {pending} is downloaded and waiting to be installed."),
            (Ok(_), _, Some(pending)) => format!("Claude {pending} is downloaded and waiting to be installed."),
            (Ok(latest), _, None) => format!("Claude {latest} is out. An open profile downloads it in the background, and Update appears here once it is ready."),
        });
        seen.checking = false;
    }
}

impl Seen {
    /// A new version is installed and this window still runs the old one.
    fn needs_restart(&self, profile: &Profile) -> bool {
        matches!((&profile.version, &self.installed), (Some(running), Some(installed)) if profiles::compare(running, installed) == std::cmp::Ordering::Less)
    }
}
