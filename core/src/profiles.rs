//! Claude Desktop profiles on macOS: one data folder each, all running the same app.
use crate::clients::{Limits, Window};
use crate::desktop::object;
use crate::paths::{children, name};
use crate::tools::run;
use crate::Problem;
use serde::Serialize;
use std::cmp::Ordering;
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::Duration;

const APP: &str = "/Applications/Claude.app";
const PROGRAM: &str = "/Applications/Claude.app/Contents/MacOS/Claude";

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Profile {
    /// The main profile is 1.
    pub id: u32,
    pub label: String,
    /// The id that Claude Desktop reports.
    pub account_id: Option<String>,
    pub running: bool,
    /// The version its window runs. It stays the old one until the profile is opened again.
    pub version: Option<String>,
    #[serde(skip)]
    pub folder: PathBuf,
}

pub type Running = BTreeMap<u32, BTreeSet<i32>>;

pub fn is_supported() -> bool { cfg!(target_os = "macos") }

/// Newer versions have greater numbers, part by part.
pub fn compare(a: &str, b: &str) -> Ordering {
    let parts = |text: &str| text.split('.').map(|p| p.parse::<u64>().unwrap_or(0)).collect::<Vec<_>>();
    let (mut a, mut b) = (parts(a), parts(b));
    let length = a.len().max(b.len());
    a.resize(length, 0);
    b.resize(length, 0);
    a.cmp(&b)
}

/// Reads only the id of the account from `config.json`. The file also holds Claude's sign-in cache, which is dropped.
pub fn list(support: &Path) -> Vec<Profile> {
    let mut found: Vec<Profile> = children(support).into_iter().filter(|p| p.is_dir()).filter_map(|folder| {
        let id = match name(&folder).as_str() { "Claude" => 1, other => other.strip_prefix("Claude-Account")?.parse().ok().filter(|n| *n > 1)? };
        let account_id = object(&folder.join("config.json")).and_then(|c| c["lastKnownAccountUuid"].as_str().map(str::to_owned));
        Some(Profile { id, label: if id == 1 { "Main".into() } else { format!("Account{id}") }, account_id, running: false, version: None, folder })
    }).collect();
    found.sort_by_key(|p| p.id);
    found
}

/// The main process of every open profile.
pub fn running(profiles: &[Profile]) -> Running {
    let mut command = Command::new("/bin/ps");
    command.args(["-axww", "-o", "pid=,command="]);
    run(command, Duration::from_secs(5), None).map_or_else(Running::new, |(_, list)| running_in(profiles, &list))
}

fn running_in(profiles: &[Profile], processes: &str) -> Running {
    let mut found = Running::new();
    for line in processes.lines() {
        let Some((pid, command)) = line.trim_start().split_once(' ') else { continue };
        let Ok(pid) = pid.parse() else { continue };
        let Some(arguments) = command.trim_start().strip_prefix(PROGRAM).filter(|rest| rest.is_empty() || rest.starts_with(' ')) else { continue };
        let id = match arguments.split_once("--user-data-dir=") {
            None => Some(1),
            // "Claude" is the beginning of "Claude-Account2", so the folder must end there.
            Some((_, folder)) => profiles.iter().find(|p| folder.strip_prefix(&*p.folder.to_string_lossy()).is_some_and(|rest| rest.is_empty() || rest.starts_with(' '))).map(|p| p.id),
        };
        if let Some(id) = id { found.entry(id).or_default().insert(pid); }
    }
    found
}

/// Claude notes its own version and process in the profile. A note left by an earlier process does not count.
pub fn version(profile: &Profile, pids: &BTreeSet<i32>) -> Option<String> {
    let note = object(&profile.folder.join("mark-updaterRunningInstance"))?;
    let pid = i32::try_from(note["pid"].as_i64()?).ok()?;
    if pids.contains(&pid) { note["appVersion"].as_str().map(str::to_owned) } else { None }
}

/// The last limits that Claude Desktop noted for the profile's account. It notes them seldom, so this stands in only where nothing else is known.
pub fn noted_limits(profile: &Profile) -> Option<Limits> { notes(profile).pop().flatten().map(|(_, limits)| limits) }

/// Everything that Claude Desktop noted for the profile's account, oldest first and with the organization's id.
pub fn noted_history(profile: &Profile) -> Vec<(Option<String>, Limits)> { notes(profile).into_iter().flatten().collect() }

/// Nothing stands for a note of another account or one without limits.
fn notes(profile: &Profile) -> Vec<Option<(Option<String>, Limits)>> {
    let history = object(&profile.folder.join("plan-usage-history.json")).unwrap_or_default();
    let time = |s: &serde_json::Value| s["t"].as_f64().unwrap_or(0.0);
    let mut samples: Vec<&serde_json::Value> = history["samples"].as_array().into_iter().flatten().filter(|s| time(s) > 0.0).collect();
    samples.sort_by(|a, b| time(a).total_cmp(&time(b)));
    samples.into_iter().map(|sample| {
        // The organizations of an account appear as folders. A note from any other one is not this account's.
        if let Some(organization) = sample["org"].as_str() {
            if !profile.folder.join("claude-code-sessions").join(profile.account_id.as_ref()?).join(organization).is_dir() { return None; }
        }
        let window = |title: &str, key: &str, duration: f64| sample["u"][key].as_f64().map(|used| Window { title: title.into(), used, resets_at: None, duration: Some(duration) });
        let windows: Vec<Window> = [window("5 hours", "fh", 18_000.0), window("Week", "sd", 604_800.0)].into_iter().flatten().collect();
        (!windows.is_empty()).then(|| (sample["org"].as_str().map(Into::into), Limits { windows, read_at: time(sample) / 1000.0, ..Limits::default() }))
    }).collect()
}

fn bundle_version(app: &Path) -> Option<String> {
    let info = plist::Value::from_file(app.join("Contents/Info.plist")).ok()?;
    info.as_dictionary()?.get("CFBundleShortVersionString")?.as_string().map(str::to_owned)
}

pub fn installed() -> Option<String> { bundle_version(Path::new(APP)) }

/// An update that Claude has downloaded but cannot install while any profile is open. Until then idle profiles close themselves for it.
pub fn pending(home: &Path) -> Option<String> { pending_in(&home.join("Library/Caches/com.anthropic.claudefordesktop.ShipIt"), Path::new(APP)) }

fn pending_in(cache: &Path, app: &Path) -> Option<String> {
    let installed = bundle_version(app)?;
    children(cache).into_iter().filter(|p| name(p).starts_with("update.")).filter_map(|p| bundle_version(&p.join("Claude.app")))
        .filter(|v| compare(v, &installed) == Ordering::Greater).max_by(|a, b| compare(a, b))
}

/// The newest Claude Desktop, from the address its own updater downloads from. Asked only when the user checks.
pub fn latest() -> Result<String, Problem> {
    let problem = || Problem::new("Could not look up the latest version");
    let answer = ureq::get("https://downloads.claude.ai/releases/darwin/universal/RELEASES.json").timeout(Duration::from_secs(20)).call().map_err(|_| problem())?;
    release(&answer.into_json().map_err(|_| problem())?).ok_or_else(problem)
}

fn release(body: &serde_json::Value) -> Option<String> {
    let version = body["currentRelease"].as_str()?;
    (version.contains('.') && version.split('.').all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))).then(|| version.to_owned())
}

/// Opens a profile that is closed.
pub fn open(profile: &Profile) -> bool {
    let mut command = Command::new("/usr/bin/open");
    // Without -n macOS only brings another open profile to the front.
    command.args(["-n", "-a", APP]);
    if profile.id > 1 { command.arg("--args").arg(format!("--user-data-dir={}", profile.folder.display())); }
    run(command, Duration::from_secs(30), None).is_some_and(|(code, _)| code == 0)
}

/// Makes the folder of the next profile.
pub fn create(support: &Path) -> Result<Profile, Problem> {
    let next = list(support).last().map_or(1, |p| p.id) + 1;
    let folder = support.join(format!("Claude-Account{}", next.max(2)));
    let mut builder = std::fs::DirBuilder::new();
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    builder.create(&folder).map_err(|e| Problem::new(format!("The profile could not be made: {e}")))?;
    list(support).into_iter().find(|p| p.folder == folder).ok_or_else(|| Problem::new("The profile could not be made"))
}

/// Gives every closed profile the SSH hosts of the main one, and keeps a copy of what it had.
pub fn sync_ssh(profiles: &[Profile], running: &Running) -> Result<usize, Problem> {
    let Some(main) = profiles.iter().find(|p| p.id == 1) else { return Ok(0) };
    let source = main.folder.join("ssh_configs.json");
    if !source.exists() { return Ok(0); }
    let valid = object(&source).is_some_and(|s| s["configs"].is_array() && s["trustedHosts"].is_array());
    if !valid { return Err(Problem::new("The SSH hosts of the main profile could not be read")); }
    let failed = |e: std::io::Error| Problem::new(format!("The SSH hosts could not be copied: {e}"));
    let data = std::fs::read(&source).map_err(failed)?;
    let mut count = 0;
    for profile in profiles.iter().filter(|p| p.id > 1 && !running.contains_key(&p.id)) {
        let target = profile.folder.join("ssh_configs.json");
        match std::fs::read(&target) {
            Ok(old) if old == data => continue,
            Ok(old) => crate::save_file(&profile.folder.join(format!("ssh_configs.backup-{}.json", chrono::Local::now().format("%Y%m%d-%H%M%S"))), &old).map_err(failed)?,
            Err(_) => {}
        }
        crate::save_file(&target, &data).map_err(failed)?;
        count += 1;
    }
    Ok(count)
}

// Closing and updating

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stage { Closing, Installing, Reopening }

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    Done,
    /// These did not close, for example because Claude asked something. The others were opened again.
    StillOpen(Vec<u32>),
    NotInstalled,
    /// Other profiles are open than the user agreed to close. Nothing was closed.
    Changed,
}

/// What the control below needs from the computer.
pub trait System {
    fn running(&self) -> Running;
    /// The same request as Cmd+Q: Claude saves its state and may refuse.
    fn quit(&self, pid: i32);
    fn installed(&self) -> Option<String>;
    fn open(&self, id: u32) -> bool;
    fn pause(&self, seconds: u64);
}

/// Closes, reopens and updates profiles. A downloaded update is installed only once every one of them has closed.
/// Nothing is ever forced to quit.
pub struct Control<S: System>(pub S);

impl<S: System> Control<S> {
    /// Returns the profiles that are still open after a minute.
    pub fn close(&self, ids: &[u32]) -> Vec<u32> {
        let targets: Running = self.0.running().into_iter().filter(|(id, _)| ids.contains(id)).collect();
        for pid in targets.values().flatten() { self.0.quit(*pid); }
        self.remaining(&targets)
    }

    /// Closes one profile and opens it again, which is enough when the new version is already installed.
    /// The second value names profiles that closed and did not open again.
    pub fn restart(&self, id: u32, report: impl Fn(Stage)) -> (Outcome, Vec<u32>) {
        report(Stage::Closing);
        let open = self.close(&[id]);
        if !open.is_empty() { return (Outcome::StillOpen(open), vec![]); }
        report(Stage::Reopening);
        (Outcome::Done, self.reopen(vec![id]))
    }

    /// `agreed` are the profiles the user was told about.
    pub fn update(&self, to: &str, agreed: &[u32], report: impl Fn(Stage)) -> (Outcome, Vec<u32>) {
        report(Stage::Closing);
        let before = self.0.running();
        if !before.keys().all(|id| agreed.contains(id)) { return (Outcome::Changed, vec![]); }
        for pid in before.values().flatten() { self.0.quit(*pid); }
        let open = self.remaining(&before);
        if !open.is_empty() {
            let closed = before.keys().copied().filter(|id| !open.contains(id)).collect();
            return (Outcome::StillOpen(open), self.reopen(closed));
        }
        report(Stage::Installing);
        let done = self.wait(180, || self.0.installed().is_some_and(|v| compare(&v, to) != Ordering::Less));
        report(Stage::Reopening);
        // The installer starts the main profile itself. Opening it at the same moment would start it twice.
        if done { self.wait(15, || self.0.running().contains_key(&1)); }
        (if done { Outcome::Done } else { Outcome::NotInstalled }, self.reopen(before.into_keys().collect()))
    }

    /// Compares processes, not profiles: the installer may start the main profile again at once.
    fn remaining(&self, targets: &Running) -> Vec<u32> {
        let left = || { let now: BTreeSet<i32> = self.0.running().into_values().flatten().collect(); targets.iter().filter(|(_, pids)| !pids.is_disjoint(&now)).map(|(id, _)| *id).collect::<Vec<_>>() };
        self.wait(60, || left().is_empty());
        left()
    }

    fn reopen(&self, ids: Vec<u32>) -> Vec<u32> {
        let mut failed = vec![];
        for id in ids {
            if self.0.running().contains_key(&id) { continue; }
            if !self.0.open(id) { failed.push(id); }
            self.0.pause(2);
        }
        failed
    }

    fn wait(&self, limit: u64, ready: impl Fn() -> bool) -> bool {
        for _ in 0..limit { if ready() { return true; } self.0.pause(1); }
        ready()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    /// Claude Desktop with its installer. Time passes only in `pause`.
    struct Fake { open: Running, version: &'static str, closed_for: u64, log: Vec<String>, refuses: Vec<i32>, installs: bool, broken: Vec<u32> }
    struct Desktop(Mutex<Fake>);
    impl Desktop {
        fn new(change: impl Fn(&mut Fake)) -> Control<Desktop> {
            let mut fake = Fake { open: [(1, [10].into()), (2, [20].into())].into(), version: "1.0", closed_for: 0, log: vec![], refuses: vec![], installs: true, broken: vec![] };
            change(&mut fake);
            Control(Desktop(Mutex::new(fake)))
        }
    }
    impl System for Desktop {
        fn running(&self) -> Running { self.0.lock().unwrap().open.clone() }
        fn quit(&self, pid: i32) { let mut f = self.0.lock().unwrap(); if !f.refuses.contains(&pid) { f.open.retain(|_, p| !p.contains(&pid)); } }
        fn installed(&self) -> Option<String> { Some(self.0.lock().unwrap().version.into()) }
        fn open(&self, id: u32) -> bool {
            let mut f = self.0.lock().unwrap();
            let line = format!("open {id} at {}", f.version);
            f.log.push(line);
            if f.broken.contains(&id) { return false; }
            f.open.insert(id, [100 + id as i32].into());
            true
        }
        fn pause(&self, seconds: u64) {
            let mut f = self.0.lock().unwrap();
            if !f.open.is_empty() || !f.installs || f.version != "1.0" { return; }
            f.closed_for += seconds;
            // The installer starts the main profile when it is done.
            if f.closed_for >= 5 { f.version = "2.0"; f.open.insert(1, [50].into()); }
        }
    }
    fn log(c: &Control<Desktop>) -> Vec<String> { c.0 .0.lock().unwrap().log.clone() }
    fn open_ids(c: &Control<Desktop>) -> Vec<u32> { c.0.running().into_keys().collect() }

    #[test]
    fn an_update_closes_installs_and_reopens() {
        let c = Desktop::new(|_| {});
        assert_eq!(c.update("2.0", &[1, 2], |_| {}), (Outcome::Done, vec![]));
        // The installer started the main profile, so only the other one is opened.
        assert_eq!((log(&c), open_ids(&c)), (vec!["open 2 at 2.0".to_string()], vec![1, 2]));
    }

    #[test]
    fn an_update_stops_when_a_profile_stays_open() {
        let c = Desktop::new(|f| f.refuses = vec![20]);
        assert_eq!(c.update("2.0", &[1, 2], |_| {}), (Outcome::StillOpen(vec![2]), vec![]));
        assert_eq!((log(&c), open_ids(&c)), (vec!["open 1 at 1.0".to_string()], vec![1, 2]));
    }

    #[test]
    fn profiles_come_back_when_nothing_is_installed() {
        let c = Desktop::new(|f| { f.installs = false; f.broken = vec![2]; });
        assert_eq!(c.update("2.0", &[1, 2], |_| {}), (Outcome::NotInstalled, vec![2]));
        assert_eq!(open_ids(&c), [1]);
    }

    #[test]
    fn nothing_closes_when_more_is_open_than_agreed() {
        let c = Desktop::new(|_| {});
        assert_eq!(c.update("2.0", &[1], |_| {}), (Outcome::Changed, vec![]));
        assert_eq!((log(&c).len(), open_ids(&c)), (0, vec![1, 2]));
    }

    #[test]
    fn closing_and_restarting_touch_one_profile() {
        let c = Desktop::new(|_| {});
        assert!(c.close(&[2]).is_empty());
        assert_eq!(open_ids(&c), [1]);
        assert_eq!(c.restart(1, |_| {}), (Outcome::Done, vec![]));
        assert_eq!(log(&c), ["open 1 at 1.0"]);
    }

    #[test]
    fn running_profiles_are_found_by_their_folder() {
        let base = "/Users/a/Library/Application Support/";
        let profiles: Vec<Profile> = [(1, "Claude"), (2, "Claude-Account2"), (3, "Claude-Account3")].iter()
            .map(|(id, n)| Profile { id: *id, label: String::new(), account_id: None, running: false, version: None, folder: format!("{base}{n}").into() }).collect();
        let found = running_in(&profiles, &format!("  12 {PROGRAM}\n 345 {PROGRAM} --user-data-dir={base}Claude-Account2\n9 /bin/zsh -c {PROGRAM}\n7 {PROGRAM} --user-data-dir={base}Claude-Account3 --x\n8 {PROGRAM}Helper"));
        assert_eq!(found, [(1, [12].into()), (2, [345].into()), (3, [7].into())].into());
    }

    #[test]
    fn versions_and_releases_are_checked() {
        assert_eq!((compare("20.9", "20.10"), compare("1.0", "1.0.0"), compare("2", "1.9.9")), (Ordering::Less, Ordering::Equal, Ordering::Greater));
        assert_eq!(release(&serde_json::json!({"currentRelease": "20.10192.1"})).as_deref(), Some("20.10192.1"));
        assert_eq!(release(&serde_json::json!({"currentRelease": "<b>x.1</b>"})), None);
    }

    #[test]
    fn profiles_ssh_hosts_and_a_waiting_update_are_read_from_their_files() {
        let root = std::env::temp_dir().join(format!("gaugewell-profiles-{}", uuid::Uuid::new_v4()));
        let write = |path: &str, text: &str| { let file = root.join(path); std::fs::create_dir_all(file.parent().unwrap()).unwrap(); std::fs::write(file, text).unwrap(); };
        write("Claude/config.json", r#"{"lastKnownAccountUuid":"one","oauth:tokenCache":"secret"}"#);
        write("Claude/ssh_configs.json", r#"{"configs":[1],"trustedHosts":[]}"#);
        write("Claude-Account3/ssh_configs.json", "{}");
        write("ClaudeOther/x", "");
        write("Claude/claude-code-sessions/one/org/x.json", "{}");
        write("Claude/plan-usage-history.json", r#"{"samples":[{"t":2000,"org":"org","u":{"fh":12,"sd":40}},{"t":1000,"org":"org","u":{"fh":99}}]}"#);
        let made = create(&root).unwrap();
        assert_eq!((made.id, list(&root).iter().map(|p| p.id).collect::<Vec<_>>()), (4, vec![1, 3, 4]));
        let profiles = list(&root);
        assert_eq!(profiles[0].account_id.as_deref(), Some("one"));
        assert_eq!(noted_limits(&profiles[0]).unwrap().windows.iter().map(|w| w.used).collect::<Vec<_>>(), [12.0, 40.0]);
        assert_eq!(noted_history(&profiles[0]).iter().map(|(o, l)| (o.as_deref(), l.read_at, l.windows[0].used)).collect::<Vec<_>>(), [(Some("org"), 1.0, 99.0), (Some("org"), 2.0, 12.0)]);
        write("Claude/plan-usage-history.json", r#"{"samples":[{"t":2000,"org":"another","u":{"fh":12}}]}"#);
        assert!(noted_limits(&profiles[0]).is_none());
        assert_eq!(sync_ssh(&profiles, &[(4, [9].into())].into()).unwrap(), 1, "an open profile is left alone");
        assert_eq!(std::fs::read(root.join("Claude-Account3/ssh_configs.json")).unwrap(), std::fs::read(root.join("Claude/ssh_configs.json")).unwrap());
        assert!(children(&root.join("Claude-Account3")).iter().any(|p| name(p).starts_with("ssh_configs.backup-")));
        assert_eq!(sync_ssh(&profiles, &[(4, [9].into())].into()).unwrap(), 0);
        let info = |v: &str| format!(r#"<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>{v}</string></dict></plist>"#);
        write("App/Contents/Info.plist", &info("2.9"));
        write("cache/update.a/Claude.app/Contents/Info.plist", &info("2.10"));
        write("cache/update.b/Claude.app/Contents/Info.plist", &info("2.8"));
        assert_eq!(pending_in(&root.join("cache"), &root.join("App")).as_deref(), Some("2.10"));
        std::fs::remove_dir_all(root).unwrap();
    }
}
