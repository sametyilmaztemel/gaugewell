use chrono::{DateTime, Utc};
use gaugewell_core::center::{Center, Vault};
use gaugewell_core::clients::{claude, codex, key, Kind};
use gaugewell_core::{pace, paths::Paths, Problem};
use serde_json::json;
use std::collections::HashMap;
use std::sync::Mutex;

fn at(text: &str) -> DateTime<Utc> { DateTime::parse_from_rfc3339(text).unwrap().to_utc() }

#[test]
fn claude_limits_are_read_in_both_forms() {
    let now = at("2026-12-30T12:00:00Z");
    let read = claude::parse(&json!({"subscription_type": "team", "rate_limits": {
        "five_hour": {"utilization": 15, "resets_at": "2026-12-30T15:00:00.123456+00:00"}, "seven_day": {"utilization": 32.5, "resets_at": null}, "seven_day_opus": null,
        "model_scoped": [{"display_name": "Fable", "utilization": 23, "resets_at": 1_798_700_000}]}}), now).unwrap();
    assert_eq!(read.windows.iter().map(|w| (w.title.as_str(), w.used)).collect::<Vec<_>>(), [("5 hours", 15.0), ("Week", 32.5), ("Fable", 23.0)]);
    assert_eq!((read.windows[0].resets_at.unwrap().floor(), read.windows[1].resets_at, read.plan.as_deref()), (at("2026-12-30T15:00:00Z").timestamp() as f64, None, Some("Team")));
    let rows = claude::parse(&json!({"subscription_type": "max", "rate_limits": {"limits": [{"kind": "session", "percent": 4}, {"kind": "weekly_all", "percent": 9}]}}), now).unwrap();
    assert_eq!(rows.windows.iter().map(|w| w.title.as_str()).collect::<Vec<_>>(), ["5 hours", "Week"]);
    assert!(claude::parse(&json!({"subscription_type": null}), now).unwrap_err().needs_login);
    assert!(!claude::parse(&json!({"subscription_type": "pro", "rate_limits": null}), now).unwrap_err().needs_login);
}

#[test]
fn codex_limits_are_read() {
    let read = codex::parse(&json!({"rateLimits": {"planType": "plus", "primary": {"usedPercent": 42, "windowDurationMins": 300, "resetsAt": 1_798_700_000},
        "secondary": {"usedPercent": 6, "windowDurationMins": 10080, "resetsAt": null}, "credits": {"hasCredits": true, "balance": "12.5"}}}), Utc::now()).unwrap();
    assert_eq!(read.windows.iter().map(|w| w.title.as_str()).collect::<Vec<_>>(), ["5 hours", "Week"]);
    assert_eq!(read.amounts[0].value, 12.5);
    assert!(codex::parse(&json!({"rateLimits": {}}), Utc::now()).is_err());
}

#[test]
fn key_answers_are_read() {
    let now = at("2027-01-01T13:14:10Z");
    let go = |rolling| key::parse(Kind::OpencodeGo, &json!({"usage": {"rolling": rolling, "weekly": {"status": "rate-limited", "percent": 99, "resetsAt": "2027-01-04T00:00:00.000Z"},
        "monthly": {"status": "ok", "percent": 54, "resetsAt": "2027-01-13T15:00:28.000Z"}}}), now).unwrap();
    let idle = go(json!({"status": "ok", "percent": 0, "resetsAt": "2027-01-01T18:14:10.316Z"}));
    assert_eq!(idle.windows.iter().map(|w| w.used).collect::<Vec<_>>(), [0.0, 100.0, 54.0]);
    assert_eq!((idle.windows[0].resets_at, idle.windows[2].duration), (None, Some(31.0 * 86_400.0)));
    assert!(go(json!({"status": "ok", "percent": 12, "resetsAt": "2027-01-01T15:00:00.000Z"})).windows[0].resets_at.is_some());
    let router = key::parse(Kind::Openrouter, &json!({"data": {"limit_remaining": 7.5, "usage_monthly": 2, "usage": 90}}), now).unwrap();
    assert_eq!(router.amounts.iter().map(|a| a.value).collect::<Vec<_>>(), [7.5, 2.0]);
    assert_eq!(key::parse(Kind::Openrouter, &json!({"data": {"limit_remaining": null, "usage": 90}}), now).unwrap().amounts[0].title, "Spent");
    assert_eq!(key::parse(Kind::Deepseek, &json!({"balance_infos": [{"currency": "USD", "total_balance": "4.20"}]}), now).unwrap().amounts[0].value, 4.2);
    assert!(key::parse(Kind::Deepseek, &json!({}), now).is_err());
}

#[test]
fn pace_waits_before_it_judges() {
    let hour = 3600.0;
    assert!(pace::is_fast(60.0, 4.0 * hour, 5.0 * hour, 0.0));
    assert!(!pace::is_fast(10.0, 4.0 * hour, 5.0 * hour, 0.0));
    assert!(!pace::is_fast(60.0, 5.0 * hour - 30.0, 5.0 * hour, 0.0) && !pace::is_fast(60.0, -1.0, 5.0 * hour, 0.0));
}

#[derive(Default)]
struct Memory(Mutex<HashMap<String, String>>);
impl Vault for Memory {
    fn save(&self, id: &str, key: &str) -> Result<(), Problem> { self.0.lock().unwrap().insert(id.into(), key.into()); Ok(()) }
    fn load(&self, id: &str) -> Result<String, Problem> { self.0.lock().unwrap().get(id).cloned().ok_or_else(|| Problem::login("missing")) }
    fn remove(&self, id: &str) { self.0.lock().unwrap().remove(id); }
}

#[test]
fn a_damaged_account_list_is_left_as_it_is() {
    let home = std::env::temp_dir().join(format!("gaugewell-test-{}", uuid::Uuid::new_v4()));
    let paths = Paths::under(&home);
    let file = paths.data.join("accounts.json");
    std::fs::create_dir_all(&paths.data).unwrap();
    std::fs::write(&file, "damaged").unwrap();
    let center = Center::new(paths, Box::new(Memory::default()));
    assert!(center.problem().is_some() && center.add_key(Kind::Openrouter, "k").is_err() && center.remove("x").is_err());
    assert_eq!(std::fs::read_to_string(&file).unwrap(), "damaged");
    std::fs::remove_dir_all(home).unwrap();
}

/// Plays the vendors' tools with a script.
#[cfg(unix)]
mod tools {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn existing_and_new_sign_ins_are_kept_apart() {
        let home = std::env::temp_dir().join(format!("gaugewell-test-{}", uuid::Uuid::new_v4()));
        let paths = Paths::under(&home);
        let bin = home.join(".local/bin");
        std::fs::create_dir_all(&bin).unwrap();
        // Signed in by a file in the account's folder; the existing sign-in has one in the home folder.
        let script = format!(r#"#!/bin/sh
[ -n "$ANTHROPIC_API_KEY" ] && exit 9
d="${{CLAUDE_CONFIG_DIR:-{home}}}"
case "$1 $2" in
"auth status") if [ -f "$d/in" ]; then echo "{{\"loggedIn\":true,\"email\":\"$(cat "$d/in")\",\"subscriptionType\":\"max\"}}"; else echo '{{"loggedIn":false}}'; fi;;
"auth login") echo new@example.com > "$d/in";;
"auth logout") rm -f "$d/in";;
*) read line; echo '{{"type":"system"}}'; echo '{{"type":"control_response","response":{{"subtype":"success","response":{{"subscription_type":"max","rate_limits":{{"five_hour":{{"utilization":7}}}}}}}}}}'; sleep 30;;
esac
"#, home = home.display());
        std::fs::write(bin.join("claude"), script).unwrap();
        std::fs::write(bin.join("codex"), "#!/bin/sh\nexit 1\n").unwrap();
        for tool in ["claude", "codex"] { std::fs::set_permissions(bin.join(tool), std::fs::Permissions::from_mode(0o755)).unwrap(); }
        std::fs::write(home.join("in"), "old@example.com").unwrap();
        std::env::set_var("ANTHROPIC_API_KEY", "must not reach the tool");

        let center = Center::new(paths.clone(), Box::new(Memory::default()));
        let started = std::time::Instant::now();
        center.refresh(false, Utc::now());
        assert!(started.elapsed().as_secs() < 20, "the tool is ended after its answer");
        let list = center.list();
        assert_eq!((list.len(), list[0].name.as_str(), list[0].existing, list[0].limits.as_ref().unwrap().windows[0].used), (1, "old@example.com", true, 7.0));
        let new = center.sign_in(Kind::Claude, None).unwrap();
        assert_eq!((new.name.as_str(), new.existing), ("new@example.com", false));
        assert_eq!(center.sign_in(Kind::Claude, None).unwrap().name, "new@example.com");
        assert_eq!(center.list().len(), 2, "the same account again takes the old one's place");
        // Removing the existing one must not sign the tool out, and it must stay away.
        center.remove("existing-claude").unwrap();
        assert!(home.join("in").exists());
        let again = Center::new(paths.clone(), Box::new(Memory::default()));
        again.refresh(true, Utc::now());
        assert_eq!(again.list().iter().map(|a| a.name.as_str()).collect::<Vec<_>>(), ["new@example.com"]);
        // A clock that was a day ahead must not stop the reading.
        again.refresh(false, Utc::now() + chrono::Duration::days(1));
        again.refresh(false, Utc::now());
        assert!((again.list()[0].limits.as_ref().unwrap().read_at - Utc::now().timestamp() as f64).abs() < 30.0);
        // What an interrupted sign-in left behind is removed, and nothing else.
        std::fs::create_dir_all(paths.data.join("sign-ins/lost")).unwrap();
        again.clean();
        assert!(!paths.data.join("sign-ins/lost").exists() && std::fs::read_dir(paths.data.join("sign-ins")).unwrap().count() == 1);
        // Without the tool the account can still be removed.
        std::fs::remove_file(bin.join("claude")).unwrap();
        again.remove(&again.list()[0].id).unwrap();
        assert!(again.list().is_empty() && std::fs::read_dir(paths.data.join("sign-ins")).unwrap().next().is_none());
        std::fs::remove_dir_all(home).unwrap();
    }
}
