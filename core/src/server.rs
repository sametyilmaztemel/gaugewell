//! Worker accounts and API use on an SSH host, as its `ekip-ozet` command prints them. Holds no credential and no conversation text.
use crate::clients::{Limits, Window};
use crate::summary::{first_day, Day, CHART_DAYS, PERIODS};
use crate::tools::{run, Stop};
use crate::{Problem, Tokens};
use chrono::{DateTime, NaiveDate};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::path::Path;
use std::process::Command;
use std::time::Duration;

/// Input, output, cache reads, cache writes and messages.
type Counts = Vec<i64>;
type Models = BTreeMap<String, Counts>;
type Days = BTreeMap<String, Models>;

/// Not emails, so they cannot collide with an account.
pub const WORKERS: &str = "server:workers";
pub const API: &str = "server:api";

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct RawWindow { title: String, used: f64, resets_at: Option<String>, seconds: f64 }

#[derive(Debug, Clone, Deserialize)]
struct Usage { total: Counts, #[serde(default)] roles: Models, #[serde(default)] models: Models }

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Account {
    pub slot: i64,
    /// Hands out the work. It may use an API key or an account of its own.
    #[serde(default)]
    is_lead: bool,
    /// Pays per use with an API key, so it has no limits.
    #[serde(default)]
    pub uses_key: bool,
    /// Dollars per period, from answers that carry no days.
    #[serde(default)]
    cost: BTreeMap<String, f64>,
    pub email: String,
    pub needs_login: bool,
    limits_read: bool,
    windows: Vec<RawWindow>,
    login_ends: Option<f64>,
    pub running: i64,
    usage: BTreeMap<String, Usage>,
}

#[derive(Debug, Clone, Deserialize)]
struct Daily { workers: BTreeMap<String, Days>, api: Days }

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    version: i64,
    pub generated_at: f64,
    pub workers: i64,
    pub worker_limit: i64,
    pub paused: bool,
    pub accounts: Vec<Account>,
    /// Tokens per day, which this app keeps and adds to its total. Missing in answers of an older command, like the ones below.
    days: Option<Daily>,
    #[serde(default)]
    api_cost: BTreeMap<String, f64>,
    /// False when the API use could not be read just now, so the figures are older.
    pub api_read: Option<bool>,
    #[serde(default)]
    pub unpriced: Vec<String>,
    /// The server's current day.
    today: Option<String>,
}

fn tokens(counts: &[i64]) -> Tokens {
    match counts { [input, output, cache_read, cache_write, messages] => Tokens { input: *input, output: *output, cache_read: *cache_read, cache_write: *cache_write, messages: *messages }, _ => Tokens::default() }
}
fn sum<'a>(counts: impl IntoIterator<Item = &'a Counts>) -> Tokens { counts.into_iter().fold(Tokens::default(), |mut all, c| { all += tokens(c); all }) }

/// Largest first.
fn ranked(groups: &Models) -> Vec<Value> {
    let mut rows: Vec<(&String, i64)> = groups.iter().map(|(name, counts)| (name, tokens(counts).total())).collect();
    rows.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    rows.into_iter().map(|(name, total)| json!({"name": name, "total": total})).collect()
}

/// An SSH host as it is written in `~/.ssh/config`. Anything that ssh could take for an option is refused.
pub fn is_valid_host(host: &str) -> bool {
    host.starts_with(|c: char| c.is_ascii_alphanumeric()) && host.chars().all(|c| c.is_ascii_alphanumeric() || "._@-".contains(c))
}

impl Status {
    pub fn parse(text: &str) -> Result<Status, Problem> {
        serde_json::from_str::<Status>(text).ok().filter(|s| s.version == 1).ok_or_else(|| Problem::new("The server answered in a form this version cannot read"))
    }

    /// Uses the user's own SSH set-up and never asks for a password.
    pub fn read(host: &str, stop: Option<&Stop>) -> Result<Status, Problem> {
        if !is_valid_host(host) { return Err(Problem::new(format!("This is not an SSH host name: {host}"))); }
        let mut command = Command::new(if cfg!(windows) { "ssh" } else { "/usr/bin/ssh" });
        command.args(["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=15", "--", host, "~/.local/bin/ekip-ozet"]);
        match run(command, Duration::from_secs(75), stop) {
            None => Err(Problem::new(format!("{host} did not answer"))),
            // ssh itself uses 255. Anything else came from the command on the server.
            Some((255, _)) => Err(Problem::new(format!("Could not reach {host}"))),
            Some((0, output)) => Status::parse(&output),
            Some((code, _)) => Err(Problem::new(format!("The summary command failed on {host} ({code})"))),
        }
    }

    pub fn counts_toward_total(&self) -> bool { self.days.is_some() }
    pub fn lead(&self) -> Option<&Account> { self.accounts.iter().find(|a| a.uses_key) }

    fn limits(&self, account: &Account) -> Option<Limits> {
        account.limits_read.then(|| Limits {
            windows: account.windows.iter().map(|w| Window {
                title: w.title.clone(), used: w.used, duration: Some(w.seconds),
                resets_at: w.resets_at.as_deref().and_then(|t| DateTime::parse_from_rfc3339(t).ok()).map(|t| t.timestamp() as f64),
            }).collect(),
            read_at: self.generated_at, ..Limits::default()
        })
    }

    /// The limits that were read, by email.
    pub fn all_limits(&self) -> Vec<(String, Limits)> {
        self.accounts.iter().filter(|a| !a.uses_key && !a.email.is_empty()).filter_map(|a| Some((a.email.to_lowercase(), self.limits(a)?))).collect()
    }

    /// What the panel shows of the workers.
    pub fn view(&self, now: f64) -> Value {
        let accounts: Vec<Value> = self.accounts.iter().filter(|a| !a.uses_key).map(|account| {
            let limits = self.limits(account);
            let fast: Vec<bool> = limits.iter().flat_map(|l| &l.windows).map(|w| matches!((w.resets_at, w.duration), (Some(r), Some(d)) if crate::pace::is_fast(w.used, r, d, now))).collect();
            // Whole days until the sign-in ends, once that is a week away or less.
            let login_days = account.login_ends.map(|end| ((end - now) / 86_400.0).floor()).filter(|d| *d <= 7.0).map(|d| d.max(0.0));
            let usage: BTreeMap<&str, Value> = account.usage.iter().map(|(period, u)| (period.as_str(), json!({"total": tokens(&u.total).total(), "messages": tokens(&u.total).messages, "roles": ranked(&u.roles), "models": ranked(&u.models)}))).collect();
            json!({"slot": account.slot, "isLead": account.is_lead, "email": account.email, "needsLogin": account.needs_login, "running": account.running, "limits": limits, "fast": fast, "loginDays": login_days, "usage": usage})
        }).collect();
        json!({"workers": self.workers, "workerLimit": self.worker_limit, "paused": self.paused, "accounts": accounts, "readAt": self.generated_at,
               "counts": self.counts_toward_total(), "apiRead": self.api_read, "unpriced": self.unpriced, "lead": self.lead().map(|l| json!({"running": l.running, "needsLogin": l.needs_login}))})
    }
}

/// What the workers and the API key used, per day. Kept here because the server forgets after a month.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct History {
    workers: BTreeMap<String, Days>,
    api: Days,
    api_cost: BTreeMap<String, f64>,
}

fn day(text: &str) -> Option<NaiveDate> { NaiveDate::parse_from_str(text, "%Y-%m-%d").ok() }

/// Days only grow. A smaller count means that the server has dropped part of an old day, so the larger one stays.
fn merge(fresh: &Days, known: &mut Days) {
    for (day, models) in fresh {
        for (model, counts) in models.iter().filter(|(_, c)| c.len() == 5 && c.iter().all(|n| *n >= 0)) {
            let old = known.get(day).and_then(|m| m.get(model)).map_or(0, |c| tokens(c).total());
            if tokens(counts).total() >= old { known.entry(day.clone()).or_default().insert(model.clone(), counts.clone()); }
        }
    }
}

impl History {
    pub fn has_api(&self) -> bool { !self.api.is_empty() }

    pub fn merge(&mut self, status: &Status) {
        let Some(days) = &status.days else { return };
        for (account, fresh) in &days.workers { merge(fresh, self.workers.entry(account.clone()).or_default()); }
        // The newest price wins, but not for a day of which the server has dropped a part.
        let total = |days: &Days, day: &String| days.get(day).map_or(0, |m| sum(m.values()).total());
        for (day, cost) in &status.api_cost {
            if total(&days.api, day) >= total(&self.api, day) { self.api_cost.insert(day.clone(), *cost); }
        }
        merge(&days.api, &mut self.api);
    }

    fn since<'a, V>(days: &'a BTreeMap<String, V>, period: &str, today: NaiveDate) -> impl Iterator<Item = (NaiveDate, &'a V)> {
        let length = PERIODS.iter().find(|(name, _)| *name == period).and_then(|(_, days)| *days);
        let start = length.map(|d| first_day(today, d));
        days.iter().filter_map(move |(text, value)| day(text).filter(|d| start.is_none_or(|s| *d >= s)).map(|d| (d, value)))
    }

    pub fn workers(&self, period: &str, today: NaiveDate) -> Tokens {
        self.workers.values().flat_map(|days| Self::since(days, period, today)).fold(Tokens::default(), |mut all, (_, models)| { all += sum(models.values()); all })
    }
    pub fn api(&self, period: &str, today: NaiveDate) -> Tokens {
        Self::since(&self.api, period, today).fold(Tokens::default(), |mut all, (_, models)| { all += sum(models.values()); all })
    }
    pub fn cost(&self, period: &str, today: NaiveDate) -> f64 { Self::since(&self.api_cost, period, today).map(|(_, cost)| cost).sum() }

    /// The server's part of the chart, as two accounts of their own.
    pub fn chart(&self, today: NaiveDate) -> Vec<Day> {
        let first = first_day(today, CHART_DAYS);
        let mut found: BTreeMap<(NaiveDate, &str), Tokens> = BTreeMap::new();
        let all = self.workers.values().flatten().map(|d| (WORKERS, d)).chain(self.api.iter().map(|d| (API, d)));
        for (account, (text, models)) in all {
            if let Some(day) = day(text).filter(|d| (first..=today).contains(d)) { *found.entry((day, account)).or_default() += sum(models.values()); }
        }
        found.into_iter().filter(|(_, t)| t.total() > 0).map(|((day, account), tokens)| Day { day, account: account.into(), tokens }).collect()
    }

    /// The totals of each period, with the cost and the models of the API. An older command sends the lead's figures without days.
    pub fn view(&self, today: NaiveDate, status: Option<&Status>) -> Value {
        let lead = status.filter(|s| !s.counts_toward_total()).and_then(Status::lead);
        let periods: BTreeMap<&str, Value> = PERIODS.iter().map(|(period, _)| {
            let mut models = Models::new();
            for (_, used) in Self::since(&self.api, period, today) {
                for (model, counts) in used { let all = models.entry(model.clone()).or_insert_with(|| vec![0; 5]); for (a, b) in all.iter_mut().zip(counts) { *a += b; } }
            }
            let (mut shown, mut cost) = (self.api(period, today), self.cost(period, today));
            if let Some(lead) = lead {
                let key = if *period == "all" { "month" } else { period };
                let usage = lead.usage.get(key);
                models = usage.map(|u| u.models.clone()).unwrap_or_default();
                (shown, cost) = (usage.map(|u| tokens(&u.total)).unwrap_or_default(), lead.cost.get(key).copied().unwrap_or(0.0));
            }
            (*period, json!({"workers": self.workers(period, today), "api": self.api(period, today), "apiShown": shown, "cost": cost, "models": ranked(&models)}))
        }).collect();
        json!(periods)
    }
}

/// The history of every server that was ever entered, in one file.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Archive { #[serde(default)] pub hosts: BTreeMap<String, History> }

impl Archive {
    /// A file that cannot be understood is moved aside, never overwritten.
    pub fn load(path: &Path) -> std::io::Result<Archive> {
        let data = match std::fs::read(path) {
            Ok(data) => data,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Archive::default()),
            Err(error) => return Err(error),
        };
        if let Ok(archive) = serde_json::from_slice(&data) { return Ok(archive); }
        crate::set_aside(path)?;
        Ok(Archive::default())
    }
    pub fn save(&self, path: &Path) -> std::io::Result<()> { crate::save_file(path, &serde_json::to_vec(self)?) }
}

/// The API credit as the user read it in the Claude Console. Anthropic offers no request for it, so the rest is counted down from here.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Credit {
    pub amount: f64,
    pub entered_at: f64,
    /// The server's day at that moment, and what had been spent on it.
    day: String,
    cost_then: f64,
}

impl Credit {
    /// Nothing when the answer does not say what was spent until now.
    pub fn new(amount: f64, now: f64, status: &Status, history: &History) -> Option<Credit> {
        let day = status.today.clone().filter(|_| status.counts_toward_total() && status.api_read == Some(true))?;
        Some(Credit { amount, entered_at: now, cost_then: history.api_cost.get(&day).copied().unwrap_or(0.0), day })
    }

    /// Earlier days are left out, so a price that the server learns later does not take old use off again.
    pub fn left(&self, history: &History) -> f64 {
        self.amount - history.api_cost.iter().map(|(day, cost)| match day.cmp(&self.day) {
            std::cmp::Ordering::Greater => *cost,
            std::cmp::Ordering::Equal => (cost - self.cost_then).max(0.0),
            std::cmp::Ordering::Less => 0.0,
        }).sum::<f64>()
    }

    /// Accepts "125.50", "125,50" and "$1,250.50".
    pub fn amount(text: &str) -> Option<f64> {
        let digits: String = text.chars().filter(|c| !c.is_whitespace() && *c != '$').collect();
        if !digits.starts_with(|c: char| c.is_ascii_digit()) || !digits.chars().all(|c| c.is_ascii_digit() || c == '.' || c == ',') { return None; }
        let Some(last) = digits.rfind(['.', ',']) else { return digits.parse().ok() };
        let (whole, rest) = (digits[..last].replace(['.', ','], ""), &digits[last + 1..]);
        // Three digits after the only kind of mark separate thousands: "1,250".
        let one_kind = !(digits.contains('.') && digits.contains(','));
        if rest.len() == 3 && one_kind && !digits.starts_with('0') { format!("{whole}{rest}").parse().ok() } else { format!("{whole}.{rest}").parse().ok() }
    }
}
