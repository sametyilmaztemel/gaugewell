//! Reads limits and balances, through the vendors' own tools or their documented requests.
use crate::desktop::object;
use crate::tools::Session;
use crate::transcript::address;
use crate::Problem;
use chrono::{DateTime, Datelike, Months, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::time::Duration;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Kind { Claude, Codex, OpencodeGo, Openrouter, Deepseek }

impl Kind {
    pub fn title(self) -> &'static str {
        match self {
            Kind::Claude => "Claude",
            Kind::Codex => "Codex",
            Kind::OpencodeGo => "OpenCode Go",
            Kind::Openrouter => "OpenRouter",
            Kind::Deepseek => "DeepSeek",
        }
    }
    /// Signs in with an API key instead of a browser.
    pub fn uses_key(self) -> bool { !matches!(self, Kind::Claude | Kind::Codex) }
}

/// One limit. Times are in seconds since 1970.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Window { pub title: String, pub used: f64, pub resets_at: Option<f64>, pub duration: Option<f64> }

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Amount { pub title: String, pub value: f64, pub currency: Option<String> }

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Limits { pub windows: Vec<Window>, pub amounts: Vec<Amount>, pub plan: Option<String>, pub read_at: f64 }

#[derive(Debug, Clone, Default, PartialEq)]
pub struct Identity { pub name: String, pub organization: Option<String>, pub organization_id: Option<String>, pub account_id: Option<String>, pub plan: Option<String> }

const HOUR: f64 = 3600.0;
const WEEK: f64 = 7.0 * 86_400.0;

fn seconds(value: &Value) -> Option<f64> {
    value.as_f64().or_else(|| DateTime::parse_from_rfc3339(value.as_str()?).ok().map(|t| t.timestamp_millis() as f64 / 1000.0))
}
fn text(value: &Value) -> Option<String> { value.as_str().map(str::to_owned) }
fn capitalized(value: &Value) -> Option<String> {
    let text = value.as_str()?;
    let first = text.chars().next()?;
    Some(first.to_uppercase().chain(text[first.len_utf8()..].chars()).collect())
}
fn now(at: DateTime<Utc>) -> f64 { at.timestamp() as f64 }

pub mod claude {
    use super::*;

    fn profile(session: &Session) -> Value { object(&session.settings_file()).map(|mut s| s["oauthAccount"].take()).unwrap_or_default() }

    /// The organization whose limits are read. Runs nothing.
    pub fn organization_id(session: &Session) -> Option<String> { text(&profile(session)["organizationUuid"]) }

    /// Prints the signed-in account. No token appears in it.
    pub fn identity(session: &Session) -> Result<Identity, Problem> {
        let status: Value = session.run(&["auth", "status", "--json"], Duration::from_secs(30), None)
            .and_then(|(_, output)| serde_json::from_str(&output).ok()).filter(Value::is_object)
            .ok_or_else(|| Problem::new("The Claude tool did not answer"))?;
        if status["loggedIn"] != true { return Err(Problem::login("Sign-in needed")); }
        // The profile sits beside Claude Code's settings. The status command may leave it out.
        let profile = profile(session);
        let email = status["email"].as_str().or(profile["emailAddress"].as_str()).and_then(address)
            .ok_or_else(|| Problem::new("Claude did not report the account's email"))?;
        Ok(Identity {
            name: email, organization: text(&status["orgName"]).or_else(|| text(&profile["organizationName"])),
            organization_id: text(&profile["organizationUuid"]), account_id: text(&profile["accountUuid"]), plan: capitalized(&status["subscriptionType"]),
        })
    }

    /// The tool's own usage request. It starts no conversation, so it spends no tokens.
    pub fn limits(session: &Session, at: DateTime<Utc>) -> Result<Limits, Problem> {
        // The account's own settings may hold hooks, which must not run every few minutes.
        let settings = session.quiet_settings();
        let mut arguments = vec!["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence", "--strict-mcp-config"];
        if let Some(path) = &settings { arguments.extend(["--settings", path]); }
        let request = json!({"type": "control_request", "request_id": "usage", "request": {"subtype": "get_usage"}});
        let answer = session.ask(&arguments, &[request], Duration::from_secs(45), |v| v["type"] == "control_response").unwrap_or_default();
        let response = &answer["response"];
        if response["subtype"] != "success" || !response["response"].is_object() { return Err(Problem::new("Could not read the limits")); }
        parse(&response["response"], at)
    }

    pub fn parse(body: &Value, at: DateTime<Utc>) -> Result<Limits, Problem> {
        if !body["subscription_type"].is_string() { return Err(Problem::login("Sign-in needed")); }
        let limits = &body["rate_limits"];
        if !limits.is_object() { return Err(Problem::new("The limits cannot be read right now")); }
        let mut read = Limits { plan: capitalized(&body["subscription_type"]), read_at: now(at), ..Limits::default() };
        let mut add = |title: &str, item: &Value, duration: f64| {
            if let Some(used) = item["utilization"].as_f64() { read.windows.push(Window { title: title.into(), used, resets_at: seconds(&item["resets_at"]), duration: Some(duration) }); }
        };
        add("5 hours", &limits["five_hour"], 5.0 * HOUR);
        for (key, title) in [("seven_day", "Week"), ("seven_day_opus", "Opus week"), ("seven_day_sonnet", "Sonnet week")] { add(title, &limits[key], WEEK); }
        for item in limits["model_scoped"].as_array().into_iter().flatten() {
            if let Some(name) = item["display_name"].as_str() { add(name, item, WEEK); }
        }
        // Newer versions list the same limits as rows.
        if read.windows.is_empty() {
            for item in limits["limits"].as_array().into_iter().flatten() {
                let (Some(used), Some(kind)) = (item["percent"].as_f64(), item["kind"].as_str()) else { continue };
                let short = kind.contains("session") || kind.contains("five_hour");
                let title = if short { "5 hours".into() } else if ["weekly", "weekly_all", "seven_day"].contains(&kind) { "Week".into() } else { kind.replace('_', " ") };
                read.windows.push(Window { title, used, resets_at: seconds(&item["resets_at"]), duration: Some(if short { 5.0 * HOUR } else { WEEK }) });
            }
        }
        if read.windows.is_empty() { return Err(Problem::new("This account reports no limits")); }
        Ok(read)
    }
}

pub mod codex {
    use super::*;

    fn ask(session: &Session, method: &str, parameters: Option<Value>) -> Result<Value, Problem> {
        let mut request = json!({"id": 2, "method": method});
        if let Some(parameters) = parameters { request["params"] = parameters; }
        let lines = [
            json!({"id": 1, "method": "initialize", "params": {"clientInfo": {"name": "gaugewell", "version": env!("CARGO_PKG_VERSION")}}}),
            json!({"method": "initialized"}), request,
        ];
        let mut answer = session.ask(&["app-server"], &lines, Duration::from_secs(45), |v| v["id"] == 2).unwrap_or_default();
        if answer["result"].is_object() { return Ok(answer["result"].take()); }
        // An expired or revoked sign-in is reported as an ordinary error.
        let message = answer["error"]["message"].as_str().unwrap_or_default().to_lowercase();
        let signed_out = ["authentication required", "could not be refreshed", "sign in again", "log in again", "401", "unauthorized"].iter().any(|t| message.contains(t));
        Err(if signed_out { Problem::login("Sign-in needed") } else { Problem::new("Could not read the Codex limits") })
    }

    pub fn identity(session: &Session) -> Result<Identity, Problem> {
        let answer = ask(session, "account/read", Some(json!({})))?;
        let account = &answer["account"];
        if !account.is_object() { return Err(Problem::login("Sign-in needed")); }
        Ok(Identity {
            name: account["email"].as_str().map_or("Codex".into(), str::to_lowercase), organization: text(&account["workspaceName"]),
            organization_id: None, account_id: None, plan: capitalized(&account["planType"]),
        })
    }

    pub fn limits(session: &Session, at: DateTime<Utc>) -> Result<Limits, Problem> { parse(&ask(session, "account/rateLimits/read", None)?, at) }

    pub fn parse(body: &Value, at: DateTime<Utc>) -> Result<Limits, Problem> {
        let limits = &body["rateLimits"];
        if !limits.is_object() { return Err(Problem::new("Could not read the Codex limits")); }
        let mut read = Limits { plan: capitalized(&limits["planType"]), read_at: now(at), ..Limits::default() };
        for item in [&limits["primary"], &limits["secondary"]] {
            let Some(used) = item["usedPercent"].as_f64() else { continue };
            let duration = item["windowDurationMins"].as_f64().map(|m| m * 60.0);
            read.windows.push(Window { title: title(duration), used, resets_at: seconds(&item["resetsAt"]), duration });
        }
        if limits["credits"]["hasCredits"] == true {
            if let Some(value) = limits["credits"]["balance"].as_str().and_then(|b| b.parse().ok()) { read.amounts.push(Amount { title: "Credits".into(), value, currency: None }); }
        }
        if read.windows.is_empty() && read.amounts.is_empty() { return Err(Problem::new("This account reports no limits")); }
        Ok(read)
    }

    fn title(duration: Option<f64>) -> String {
        match duration.map(|d| d / HOUR) {
            None => "Limit".into(),
            Some(hours) if hours < 24.0 => format!("{} hours", hours.round()),
            Some(hours) if (167.0..169.0).contains(&hours) => "Week".into(),
            Some(hours) => format!("{} days", (hours / 24.0).round()),
        }
    }
}

/// Documented requests that take the user's own API key.
pub mod key {
    use super::*;

    pub fn limits(kind: Kind, key: &str, at: DateTime<Utc>) -> Result<Limits, Problem> {
        let address = match kind {
            Kind::OpencodeGo => "https://opencode.ai/inference/go/v1/usage",
            Kind::Openrouter => "https://openrouter.ai/api/v1/key",
            Kind::Deepseek => "https://api.deepseek.com/user/balance",
            Kind::Claude | Kind::Codex => return Err(Problem::new("This account has no API key")),
        };
        // A redirect would carry the key to another address.
        let agent = ureq::AgentBuilder::new().timeout(Duration::from_secs(20)).redirects(0).user_agent(concat!("Gaugewell/", env!("CARGO_PKG_VERSION"))).build();
        let body = match agent.get(address).set("Authorization", &format!("Bearer {key}")).call() {
            Ok(answer) if answer.status() == 200 => answer.into_json::<Value>().map_err(|_| Problem::new(format!("Could not read the answer from {}", kind.title())))?,
            Err(ureq::Error::Status(403, _)) if kind == Kind::OpencodeGo => return Err(Problem::login("This key has no OpenCode Go plan")),
            Err(ureq::Error::Status(401 | 403, _)) => return Err(Problem::login("The API key was rejected")),
            Ok(answer) | Err(ureq::Error::Status(_, answer)) => return Err(Problem::new(format!("Could not read the answer from {} ({})", kind.title(), answer.status()))),
            Err(ureq::Error::Transport(_)) => return Err(Problem::new(format!("Could not reach {}", kind.title()))),
        };
        parse(kind, &body, at)
    }

    pub fn parse(kind: Kind, body: &Value, at: DateTime<Utc>) -> Result<Limits, Problem> {
        let mut read = Limits { read_at: now(at), ..Limits::default() };
        match kind {
            Kind::OpencodeGo => {
                for (key, title, duration) in [("rolling", "5 hours", Some(5.0 * HOUR)), ("weekly", "Week", Some(WEEK)), ("monthly", "Month", None)] {
                    let item = &body["usage"][key];
                    let Some(percent) = item["percent"].as_f64() else { continue };
                    let mut resets_at = seconds(&item["resetsAt"]);
                    // The 5 hours start with the first use. Until then the answer always names five hours from now.
                    if key == "rolling" && percent == 0.0 && resets_at.is_some_and(|t| t - read.read_at > 5.0 * HOUR - 120.0) { resets_at = None; }
                    let used = if item["status"] == "rate-limited" { 100.0 } else { percent };
                    read.windows.push(Window { title: title.into(), used, resets_at, duration: duration.or_else(|| month_before(resets_at?)) });
                }
            }
            Kind::Openrouter => {
                let data = &body["data"];
                let mut add = |key: &str, title: &str| if let Some(value) = data[key].as_f64() { read.amounts.push(Amount { title: title.into(), value, currency: Some("USD".into()) }) };
                add("limit_remaining", "Left");
                add("usage_monthly", "Spent this month");
                if data["limit_remaining"].as_f64().is_none() && data["usage_monthly"].as_f64().is_none() { add("usage", "Spent"); }
            }
            Kind::Deepseek => {
                for item in body["balance_infos"].as_array().into_iter().flatten() {
                    let (Some(currency), Some(value)) = (text(&item["currency"]), item["total_balance"].as_str().and_then(|b| b.parse().ok())) else { continue };
                    read.amounts.push(Amount { title: "Balance".into(), value, currency: Some(currency) });
                }
            }
            Kind::Claude | Kind::Codex => {}
        }
        if read.windows.is_empty() && read.amounts.is_empty() { return Err(Problem::new(format!("{} reported nothing to show", kind.title()))); }
        Ok(read)
    }

    /// The length of the calendar month that ends then.
    fn month_before(end: f64) -> Option<f64> {
        let end = DateTime::from_timestamp(end as i64, 0)?;
        debug_assert!(end.year() > 1970);
        Some((end - end.checked_sub_months(Months::new(1))?).num_seconds() as f64)
    }
}
