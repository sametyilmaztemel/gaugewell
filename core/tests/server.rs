use chrono::NaiveDate;
use gaugewell_core::server::{is_valid_host, Archive, Credit, History, Status, API, WORKERS};

const ANSWER: &str = r#"{"version":1,"generatedAt":1798653792,"workers":1,"workerLimit":2,"paused":false,"accounts":[{"slot":1,"isLead":false,"email":"w@example.com","needsLogin":false,"limitsRead":true,"windows":[{"id":"five_hour","title":"5 hours","used":2,"resetsAt":"2026-12-30T22:30:00.123456+00:00","seconds":18000},{"id":"seven_day","title":"Week","used":40,"resetsAt":null,"seconds":604800}],"loginEnds":1798913000,"running":1,"usage":{"today":{"total":[1,2,3,4,5],"roles":{"review":[0,1,0,0,1],"implement":[1,1,3,4,4]},"models":{"claude-sonnet-5-6":[1,2,3,4,5]}}}},{"slot":0,"isLead":true,"usesKey":true,"cost":{"today":0.58},"email":"","needsLogin":true,"limitsRead":false,"windows":[],"loginEnds":null,"running":0,"usage":{"today":{"total":[7,0,0,0,1],"roles":{},"models":{"m":[7,0,0,0,1]}}}}]}"#;

fn day(text: &str) -> NaiveDate { text.parse().unwrap() }
fn status(workers: &str, api: &str, cost: &str, read: bool) -> Status {
    let end = format!(r#","today":"2027-01-01","apiRead":{read},"days":{{"workers":{workers},"api":{api}}},"apiCost":{cost},"unpriced":[]}}"#);
    Status::parse(&(ANSWER[..ANSWER.len() - 1].to_string() + &end)).unwrap()
}
fn merged(old: &History, workers: &str, api: &str, cost: &str) -> History { let mut new = old.clone(); new.merge(&status(workers, api, cost, true)); new }

#[test]
fn an_answer_is_read() {
    let old = Status::parse(ANSWER).unwrap();
    let view = old.view(1_798_653_792.0);
    let worker = &view["accounts"][0];
    assert_eq!((view["accounts"].as_array().unwrap().len(), view["counts"].as_bool(), view["lead"]["needsLogin"].as_bool()), (1, Some(false), Some(true)));
    assert_eq!((worker["usage"]["today"]["total"].as_i64(), worker["usage"]["today"]["roles"][0]["name"].as_str(), worker["loginDays"].as_f64()), (Some(10), Some("implement"), Some(3.0)));
    assert_eq!((worker["limits"]["windows"][0]["resetsAt"].as_f64(), worker["limits"]["windows"][1]["used"].as_f64()), (Some(1_798_669_800.0), Some(40.0)));
    // An older command sends the lead's figures without days.
    let today = &History::default().view(day("2026-12-30"), Some(&old))["today"];
    assert_eq!((today["apiShown"]["input"].as_i64(), today["api"]["input"].as_i64(), today["cost"].as_f64()), (Some(7), Some(0), Some(0.58)));
    assert!(Status::parse("Welcome!").is_err() && Status::parse(&ANSWER.replace(r#""version":1"#, r#""version":2"#)).is_err());
}

#[test]
fn a_lead_with_an_account_is_one_of_the_accounts() {
    let text = ANSWER.replace(r#""usesKey":true,"cost":{"today":0.58},"email":"""#, r#""usesKey":false,"cost":{},"email":"lead@example.com""#);
    let view = Status::parse(&text).unwrap().view(1_798_653_792.0);
    let of = |i: usize| (view["accounts"][i]["isLead"].as_bool(), view["accounts"][i]["email"].as_str());
    assert_eq!((of(0), of(1), view["lead"].is_null()), ((Some(false), Some("w@example.com")), (Some(true), Some("lead@example.com")), true));
}

#[test]
fn only_host_names_reach_ssh() {
    for host in ["build-box", "me@10.0.0.1", "a.b.ts.net"] { assert!(is_valid_host(host)); }
    for host in ["", "-oProxyCommand=x", "a b", "a;b", "a\nb", "$(x)"] { assert!(!is_valid_host(host)); }
    assert!(Status::read("-oProxyCommand=touch /tmp/x", None).is_err());
}

#[test]
fn days_count_toward_each_period() {
    let read = merged(&History::default(), r#"{"a@x.com":{"2027-01-01":{"m":[1,2,3,4,1]},"2026-12-26":{"m":[10,0,0,0,1]}},"b@x.com":{"2026-12-25":{"m":[100,0,0,0,1]}}}"#,
        r#"{"2027-01-01":{"m":[0,5,0,0,1],"n":[0,7,0,0,1]},"2026-08-01":{"m":[1000,0,0,0,1]}}"#, r#"{"2027-01-01":2.5,"2026-08-01":1}"#);
    let today = day("2027-01-01");
    assert_eq!(["today", "week", "month", "all"].map(|p| read.workers(p, today).total()), [10, 20, 120, 120]);
    // An answer from yesterday must not count as today.
    assert_eq!(read.workers("today", day("2027-01-02")).total(), 0);
    assert_eq!((read.api("today", today).total(), read.api("all", today).total(), read.cost("today", today), read.cost("all", today)), (12, 1012, 2.5, 3.5));
    assert_eq!(read.view(today, None)["today"]["models"][0]["name"], "n");
    let chart = read.chart(today);
    assert_eq!(chart.iter().map(|d| (d.account.as_str(), d.tokens.total())).collect::<Vec<_>>(), [(WORKERS, 100), (WORKERS, 10), (API, 12), (WORKERS, 10)]);
}

#[test]
fn days_are_kept_and_never_counted_twice() {
    let first = merged(&History::default(), r#"{"a@x.com":{"2026-12-01":{"m":[9,0,0,0,1]},"2026-12-02":{"m":[5,0,0,0,1]}}}"#, r#"{"2026-12-01":{"m":[8,0,0,0,1]}}"#, r#"{"2026-12-01":4}"#);
    // The server has dropped the first day and part of the second, and added one.
    let second = merged(&first, r#"{"a@x.com":{"2026-12-02":{"m":[3,0,0,0,1]},"2027-01-01":{"m":[1,0,0,0,1],"bad":[1]}}}"#, r#"{"2026-12-01":{"m":[2,0,0,0,1]}}"#, r#"{"2026-12-01":1}"#);
    let today = day("2027-01-01");
    assert_eq!((second.workers("all", today).total(), second.cost("all", today)), (15, 4.0));
    assert_eq!(merged(&second, r#"{"a@x.com":{"2026-12-02":{"m":[5,0,0,0,1]}}}"#, "{}", "{}"), second);
    let mut same = second.clone();
    same.merge(&Status::parse(ANSWER).unwrap());
    assert_eq!(same, second);
}

#[test]
fn the_archive_survives_and_is_not_overwritten() {
    let folder = std::env::temp_dir().join(format!("gaugewell-archive-{}", uuid::Uuid::new_v4()));
    let file = folder.join("servers.json");
    let mut archive = Archive::load(&file).unwrap();
    archive.hosts.insert("h".into(), merged(&History::default(), r#"{"a@x.com":{"2026-12-01":{"m":[9,0,0,0,1]}}}"#, "{}", "{}"));
    archive.save(&file).unwrap();
    assert_eq!(Archive::load(&file).unwrap(), archive);
    std::fs::write(&file, "broken").unwrap();
    assert!(Archive::load(&file).unwrap().hosts.is_empty());
    assert!(std::fs::read_dir(&folder).unwrap().flatten().any(|f| f.file_name().to_string_lossy().contains("unreadable-")));
    std::fs::remove_dir_all(folder).unwrap();
}

#[test]
fn credit_is_counted_down() {
    let now = status("{}", "{}", r#"{"2026-12-31":0,"2027-01-01":10}"#, true);
    let mut before = History::default();
    before.merge(&now);
    let after = merged(&before, "{}", "{}", r#"{"2027-01-01":30,"2027-01-02":5}"#);
    let credit = Credit::new(100.0, 0.0, &now, &before).unwrap();
    assert_eq!((credit.left(&before), credit.left(&after)), (100.0, 75.0));
    // A price that became known later does not take the days before the entry off again.
    assert_eq!(credit.left(&merged(&after, "{}", "{}", r#"{"2026-12-31":50}"#)), 75.0);
    assert!(Credit::new(1.0, 0.0, &status("{}", "{}", "{}", false), &before).is_none() && Credit::new(1.0, 0.0, &Status::parse(ANSWER).unwrap(), &before).is_none());
    for (text, value) in [("125.50", 125.5), ("125,5", 125.5), ("$1,250.50", 1250.5), ("1.250,50", 1250.5), ("1,250", 1250.0), ("0.125", 0.125), ("40", 40.0)] { assert_eq!(Credit::amount(text), Some(value), "{text}"); }
    for text in ["", "-5", "abc", "5 EUR", "1e9", ".", ","] { assert_eq!(Credit::amount(text), None, "{text}"); }
}
