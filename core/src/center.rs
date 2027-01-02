//! Signs accounts in and out and reads their limits. One tool runs at a time.
use crate::clients::{claude, codex, key, Identity, Kind, Limits};
use crate::paths::Paths;
use crate::tools::{Session, Stop, Tool};
use crate::Problem;
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::Duration;

/// Seconds between two reads of the same account.
pub const INTERVAL: f64 = 300.0;

/// Holds the API keys: the system's own store, or memory in tests.
pub trait Vault: Send + Sync {
    fn save(&self, id: &str, key: &str) -> Result<(), Problem>;
    fn load(&self, id: &str) -> Result<String, Problem>;
    fn remove(&self, id: &str);
}

/// An account whose limits are read here. Holds no credential.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Account {
    pub id: String,
    pub kind: Kind,
    pub name: String,
    pub organization: Option<String>,
    /// Claude's organization id. Unlike the name it never changes.
    #[serde(default)]
    pub organization_id: Option<String>,
    /// Claude's account id, which links use that carries no email.
    pub account_id: Option<String>,
    pub limits: Option<Limits>,
    pub problem: Option<String>,
    pub needs_login: bool,
    /// The sign-in that the tool already had on this computer.
    pub existing: bool,
    pub failures: u32,
    pub next_read: f64,
}

#[derive(Default, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct File {
    accounts: Vec<Account>,
    /// Existing sign-ins that the user removed from the list.
    ignored: Vec<Kind>,
}

pub struct Center {
    paths: Paths,
    vault: Box<dyn Vault>,
    state: Mutex<File>,
    load_problem: Option<String>,
    /// Held while a tool runs.
    tools: Mutex<()>,
    login: Mutex<Option<Stop>>,
    /// Held while the list is written, so that the last state is also the last one on the disk.
    saving: Mutex<()>,
    /// When to look again for a sign-in that was not there.
    next_look: Mutex<HashMap<&'static str, f64>>,
}

fn tool(kind: Kind) -> Tool { if kind == Kind::Codex { Tool::Codex } else { Tool::Claude } }
fn new_id() -> String { uuid::Uuid::new_v4().to_string() }
fn seconds(at: DateTime<Utc>) -> f64 { at.timestamp() as f64 }

impl Center {
    pub fn new(paths: Paths, vault: Box<dyn Vault>) -> Center {
        let file = paths.data.join("accounts.json");
        let (state, load_problem) = match std::fs::read(&file) {
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => (File::default(), None),
            Err(error) => (File::default(), Some(format!("The account list could not be read and was left as it is: {error}"))),
            Ok(data) => match serde_json::from_slice(&data) {
                Ok(state) => (state, None),
                Err(error) => (File::default(), Some(format!("The account list could not be read and was left as it is: {error}"))),
            },
        };
        Center { paths, vault, state: Mutex::new(state), load_problem, tools: Mutex::new(()), login: Mutex::new(None), saving: Mutex::new(()), next_look: Mutex::default() }
    }

    pub fn list(&self) -> Vec<Account> { self.state.lock().unwrap().accounts.clone() }
    pub fn problem(&self) -> Option<String> { self.load_problem.clone() }

    fn writable(&self) -> Result<(), Problem> { self.load_problem.as_ref().map_or(Ok(()), |p| Err(Problem::new(p.clone()))) }

    fn save(&self) -> Result<(), Problem> {
        self.writable()?;
        let _turn = self.saving.lock().unwrap();
        let data = serde_json::to_vec_pretty(&*self.state.lock().unwrap()).map_err(|e| Problem::new(e.to_string()))?;
        crate::write_atomic(&self.paths.data.join("accounts.json"), &data).map_err(|e| Problem::new(format!("The account list could not be saved: {e}")))
    }

    fn store(&self, account: Account) {
        let accounts = &mut self.state.lock().unwrap().accounts;
        match accounts.iter_mut().find(|a| a.id == account.id) { Some(known) => *known = account, None => accounts.push(account) }
    }

    fn folder(&self, id: &str) -> PathBuf { self.paths.data.join("sign-ins").join(id) }

    fn session(&self, kind: Kind, folder: Option<PathBuf>) -> Result<Session, Problem> {
        let tool = tool(kind);
        let program = tool.locate(&self.paths).ok_or_else(|| Problem::new(format!("{} is not installed on this computer", tool.title())))?;
        let work = self.paths.data.join("work");
        for folder in folder.iter().chain([&work]) { std::fs::create_dir_all(folder).map_err(|e| Problem::new(format!("A folder could not be made: {e}")))?; }
        Ok(Session { tool, program, folder, work, home: self.paths.home.clone() })
    }

    fn identity(session: &Session) -> Result<Identity, Problem> { if session.tool == Tool::Codex { codex::identity(session) } else { claude::identity(session) } }

    // Signing in

    /// Opens the vendor's sign-in page in the browser and waits for it. Always uses a fresh folder: the browser may
    /// return another account than expected, and that must not overwrite an existing sign-in.
    pub fn sign_in(&self, kind: Kind, email: Option<&str>) -> Result<Account, Problem> {
        self.writable()?;
        if kind.uses_key() { return Err(Problem::new("This account needs an API key")); }
        let stop = Stop::default();
        {
            let mut login = self.login.lock().unwrap();
            if login.is_some() { return Err(Problem::new("Another sign-in is waiting for the browser")); }
            *login = Some(stop.clone());
        }
        let id = new_id();
        let result = self.finish_sign_in(kind, email, &id, &stop);
        *self.login.lock().unwrap() = None;
        if result.is_err() {
            let _turn = self.tools.lock().unwrap();
            self.discard(kind, &id);
        }
        result
    }

    fn finish_sign_in(&self, kind: Kind, email: Option<&str>, id: &str, stop: &Stop) -> Result<Account, Problem> {
        let _turn = self.tools.lock().unwrap();
        let session = self.session(kind, Some(self.folder(id)))?;
        let mut arguments = if kind == Kind::Codex { vec!["login"] } else { vec!["auth", "login", "--claudeai"] };
        if let (Kind::Claude, Some(email)) = (kind, email) { arguments.extend(["--email", email]); }
        let done = session.run(&arguments, Duration::from_secs(600), Some(stop));
        if stop.is_stopped() { return Err(Problem::new("Sign-in cancelled")); }
        if done.is_none_or(|(code, _)| code != 0) { return Err(Problem::new("Sign-in was not completed")); }
        let identity = Self::identity(&session)?;
        // The same account again: the new sign-in takes over, so an expired one is repaired.
        let same = self.list().into_iter().find(|a| !a.existing && a.kind == kind && a.name == identity.name && a.organization == identity.organization
            && (kind != Kind::Codex || (a.name.contains('@') && a.limits.as_ref().and_then(|l| l.plan.clone()) == identity.plan)));
        if let Some(known) = same { self.log_out(&known); self.forget(&known); }
        let mut account = Account {
            id: id.into(), kind, name: identity.name, organization: identity.organization, organization_id: identity.organization_id, account_id: identity.account_id,
            limits: None, problem: None, needs_login: false, existing: false, failures: 0, next_read: 0.0,
        };
        self.read(&mut account, &session, Utc::now());
        self.store(account.clone());
        self.save()?;
        Ok(account)
    }

    pub fn is_signing_in(&self) -> bool { self.login.lock().unwrap().is_some() }

    pub fn cancel_sign_in(&self) { if let Some(stop) = &*self.login.lock().unwrap() { stop.stop(); } }

    /// Ends a sign-in that still waits for the browser. Without this its tool would outlive the app.
    pub fn close(&self) {
        self.cancel_sign_in();
        let end = std::time::Instant::now() + Duration::from_secs(4);
        while self.login.lock().unwrap().is_some() && std::time::Instant::now() < end { std::thread::sleep(Duration::from_millis(50)); }
    }

    /// Signs out and removes what an interrupted sign-in left behind.
    pub fn clean(&self) {
        if self.load_problem.is_some() { return; }
        let _turn = self.tools.lock().unwrap();
        for folder in crate::paths::children(&self.paths.data.join("sign-ins")) {
            let id = crate::paths::name(&folder);
            if self.list().iter().any(|a| a.id == id) { continue; }
            self.discard(if folder.join("auth.json").exists() { Kind::Codex } else { Kind::Claude }, &id);
        }
    }

    fn discard(&self, kind: Kind, id: &str) {
        let arguments: &[&str] = if kind == Kind::Codex { &["logout"] } else { &["auth", "logout"] };
        if self.folder(id).exists() { if let Ok(session) = self.session(kind, Some(self.folder(id))) { session.run(arguments, Duration::from_secs(30), None); } }
        let _ = std::fs::remove_dir_all(self.folder(id));
        self.state.lock().unwrap().accounts.retain(|a| a.id != id);
    }

    pub fn add_key(&self, kind: Kind, text: &str) -> Result<Account, Problem> {
        self.writable()?;
        let text = text.trim();
        if text.is_empty() || !kind.uses_key() { return Err(Problem::new("The API key is empty")); }
        if !text.bytes().all(|b| b.is_ascii_graphic()) { return Err(Problem::new("This is not an API key")); }
        let at = Utc::now();
        let limits = key::limits(kind, text, at)?;
        let known: Vec<Account> = self.list().into_iter().filter(|a| a.kind == kind).collect();
        // The same key keeps its row. A rejected key is replaced instead of leaving a dead row behind.
        let old = known.iter().find(|a| self.vault.load(&a.id).is_ok_and(|k| k == text)).or_else(|| known.iter().find(|a| a.needs_login));
        let id = old.map_or_else(new_id, |a| a.id.clone());
        self.vault.save(&id, text)?;
        let free = std::iter::once(kind.title().to_owned()).chain((2..).map(|n| format!("{} {n}", kind.title()))).find(|n| known.iter().all(|a| a.name != *n));
        let account = Account {
            name: old.map(|a| a.name.clone()).or(free).unwrap_or_default(), id, kind, organization: None, organization_id: None, account_id: None,
            limits: Some(limits), problem: None, needs_login: false, existing: false, failures: 0, next_read: seconds(at) + INTERVAL,
        };
        self.store(account.clone());
        self.save()?;
        Ok(account)
    }

    /// Signs the account out here. A sign-in that was there before this app only leaves the list.
    pub fn remove(&self, id: &str) -> Result<(), Problem> {
        self.writable()?;
        let Some(account) = self.list().into_iter().find(|a| a.id == id) else { return Ok(()) };
        if account.existing {
            let mut state = self.state.lock().unwrap();
            if !state.ignored.contains(&account.kind) { state.ignored.push(account.kind); }
            state.accounts.retain(|a| a.id != id);
        } else {
            let _turn = self.tools.lock().unwrap();
            // An expired sign-in has nothing left to end, and without its tool nobody could ever end it.
            let has_tool = account.kind.uses_key() || tool(account.kind).locate(&self.paths).is_some();
            if !self.log_out(&account) && !account.needs_login && has_tool { return Err(Problem::new("Signing out did not finish. Try again")); }
            self.forget(&account);
        }
        self.save()
    }

    /// Lists the sign-ins that were on this computer before, after the user had removed them.
    pub fn restore_existing(&self) { self.state.lock().unwrap().ignored.clear(); }

    /// Signs out through the tool, so that it removes its own credential.
    fn log_out(&self, account: &Account) -> bool {
        if account.kind.uses_key() || !self.folder(&account.id).exists() { return true; }
        let arguments: &[&str] = if account.kind == Kind::Codex { &["logout"] } else { &["auth", "logout"] };
        self.session(account.kind, Some(self.folder(&account.id))).ok().and_then(|s| s.run(arguments, Duration::from_secs(30), None)).is_some_and(|(code, _)| code == 0)
    }

    fn forget(&self, account: &Account) {
        if account.kind.uses_key() { self.vault.remove(&account.id); } else { let _ = std::fs::remove_dir_all(self.folder(&account.id)); }
        self.state.lock().unwrap().accounts.retain(|a| a.id != account.id);
    }

    // Reading

    /// Reads the accounts that are due. A failure keeps the last reading and waits longer each time.
    pub fn refresh(&self, force: bool, at: DateTime<Utc>) {
        self.find_existing(force, at);
        for mut account in self.list() {
            // Times in the future come from a clock that was wrong, so they do not count.
            let read = account.limits.as_ref().map_or(0.0, |l| l.read_at);
            let is_due = account.next_read <= seconds(at) || account.next_read > seconds(at) + 3600.0 || read > seconds(at) + 60.0;
            if account.needs_login || !(if force { (seconds(at) - read).abs() > 60.0 } else { is_due }) { continue; }
            if account.kind.uses_key() {
                let answer = self.vault.load(&account.id).and_then(|k| key::limits(account.kind, &k, at));
                settle(&mut account, answer, at);
            } else {
                let _turn = self.tools.lock().unwrap();
                match self.session(account.kind, (!account.existing).then(|| self.folder(&account.id))) {
                    Ok(session) => self.read(&mut account, &session, at),
                    Err(problem) => settle(&mut account, Err(problem), at),
                }
            }
            // It may have been removed while it was read.
            let mut state = self.state.lock().unwrap();
            if let Some(known) = state.accounts.iter_mut().find(|a| a.id == account.id) { *known = account; }
        }
        if self.load_problem.is_none() && !self.list().is_empty() { let _ = self.save(); }
    }

    /// Lists the account that Claude Code or Codex is already signed in with, and follows it when it changes.
    fn find_existing(&self, force: bool, at: DateTime<Utc>) {
        for (kind, id) in [(Kind::Claude, "existing-claude"), (Kind::Codex, "existing-codex")] {
            if self.state.lock().unwrap().ignored.contains(&kind) { continue; }
            let known = self.list().into_iter().find(|a| a.id == id);
            let next = known.as_ref().map(|a| a.next_read).or_else(|| self.next_look.lock().unwrap().get(id).copied()).unwrap_or(0.0);
            if !force && next > seconds(at) && next <= seconds(at) + 3600.0 { continue; }
            self.next_look.lock().unwrap().insert(id, seconds(at) + INTERVAL);
            let _turn = self.tools.lock().unwrap();
            let Ok(session) = self.session(kind, None) else { continue };
            match Self::identity(&session) {
                Ok(identity) => {
                    if known.as_ref().is_some_and(|a| a.name == identity.name && a.organization == identity.organization && !a.needs_login) { continue; }
                    self.store(Account {
                        id: id.into(), kind, name: identity.name, organization: identity.organization, organization_id: identity.organization_id, account_id: identity.account_id,
                        limits: None, problem: None, needs_login: false, existing: true, failures: 0, next_read: 0.0,
                    });
                }
                // Signed out of the tool itself: there is nothing to show or repair here.
                Err(problem) if problem.needs_login => self.state.lock().unwrap().accounts.retain(|a| a.id != id),
                Err(_) => {}
            }
        }
    }

    fn read(&self, account: &mut Account, session: &Session, at: DateTime<Utc>) {
        // Accounts from before the id was kept learn it here.
        if account.kind == Kind::Claude { account.organization_id = claude::organization_id(session).or(account.organization_id.take()); }
        let answer = if account.kind == Kind::Codex { codex::limits(session, at) } else { claude::limits(session, at) };
        settle(account, answer, at);
    }
}

fn settle(account: &mut Account, answer: Result<Limits, Problem>, at: DateTime<Utc>) {
    match answer {
        Ok(limits) => {
            account.limits = Some(limits);
            account.problem = None;
            account.needs_login = false;
            account.failures = 0;
            account.next_read = seconds(at) + INTERVAL;
        }
        Err(problem) => {
            account.problem = Some(problem.message);
            account.needs_login = problem.needs_login;
            account.failures += 1;
            account.next_read = seconds(at) + (INTERVAL * f64::from(1 << account.failures.min(4))).min(3600.0);
        }
    }
}
