use chrono::{DateTime, FixedOffset, NaiveDate};
use gaugewell_core::{engine::{Engine, Reading}, paths::Paths, summary::{CHART_DAYS, UNKNOWN}};
use std::collections::HashMap;
use std::path::PathBuf;

const ONE: &str = "11111111-1111-4111-8111-111111111111";
const TWO: &str = "22222222-2222-4222-8222-222222222222";

struct Home(PathBuf);
impl Drop for Home { fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); } }
impl Home {
    fn new() -> Home { Home(std::env::temp_dir().join(format!("gaugewell-test-{}", uuid::Uuid::new_v4()))) }
    fn write(&self, path: &str, text: &str) {
        let file = self.0.join(path);
        std::fs::create_dir_all(file.parent().unwrap()).unwrap();
        std::fs::write(file, text).unwrap();
    }
    fn record(&self, path: &str, text: &str) { self.write(&format!(".claude/projects/p/{path}"), text); }
    fn session(&self, id: &str, account: &str, created: i64) {
        self.write(&format!("Desktop profiles/Claude/claude-code-sessions/{account}/org/local_{id}.json"), &format!(r#"{{"sessionId":"local_{id}","cliSessionId":"{id}","createdAt":{created}}}"#));
    }
    fn engine(&self) -> Engine { Engine::new(Paths::under(&self.0)) }
    fn scan(&self) -> Reading { self.engine().scan(&HashMap::new(), &HashMap::new(), &now()) }
}
fn now() -> DateTime<FixedOffset> { DateTime::parse_from_rfc3339("2026-12-30T15:00:00+03:00").unwrap() }
fn line_at(id: &str, session: &str, output: i64, time: &str) -> String {
    format!(r#"{{"type":"assistant","sessionId":"{session}","timestamp":"{time}","message":{{"id":"{id}","model":"claude-opus-5-6","usage":{{"input_tokens":1,"output_tokens":{output},"cache_read_input_tokens":100,"cache_creation_input_tokens":10}}}}}}"#) + "\n"
}
fn line(id: &str, session: &str, output: i64) -> String { line_at(id, session, output, "2026-12-30T10:00:00.000Z") }
fn context(email: &str, session: &str) -> String {
    format!(r#"{{"type":"attachment","sessionId":"{session}","attachment":{{"type":"session_context","context":{{"userEmail":"The user's email address is {email}. Use it only to identify the user."}}}}}}"#) + "\n"
}
fn messages(reading: &Reading) -> Vec<(String, i64)> { reading.summary.periods["all"].iter().map(|(name, a)| (name.clone(), a.tokens.messages)).collect() }
fn pairs(list: &[(&str, i64)]) -> Vec<(String, i64)> { list.iter().map(|(n, c)| (n.to_string(), *c)).collect() }

#[test]
fn repeated_lines_count_once_with_the_largest_output() {
    let home = Home::new();
    home.session("a", ONE, 1);
    home.record("a.jsonl", &(line("m", "a", 1) + &line("m", "a", 50) + &line("m", "a", 7) + "{broken \"usage\" \"assistant\"\n"));
    let total = home.scan().summary.total("all");
    assert_eq!((total.output, total.input, total.cache_read, total.cache_write, total.messages), (50, 1, 100, 10, 1));
}

#[test]
fn subagents_and_remote_folders_belong_to_the_parent() {
    let home = Home::new();
    home.session("a", ONE, 1);
    home.record("a/subagents/agent-1.jsonl", &line("m1", "a", 1));
    home.write(".claude/projects/ssh-a/other.jsonl", &line("m2", "zzz", 1));
    home.write(".claude/projects/p/lost.jsonl", &line("m3", "lost", 1));
    assert_eq!(messages(&home.scan()), pairs(&[(ONE, 2), (UNKNOWN, 1)]));
}

#[test]
fn the_email_in_a_record_beats_the_folder() {
    let home = Home::new();
    for id in ["a", "b", "moved", "silent"] { home.session(id, ONE, 1); }
    home.record("a.jsonl", &(line("m0", "a", 1) + &context("one@example.com", "a") + &line("m1", "a", 1)));
    home.record("b.jsonl", &(context("one@example.com", "b") + &line("m2", "b", 1)));
    // Ran under another account and moved here later. One subagent has no context line.
    home.record("moved.jsonl", &(context("two@example.com", "moved") + &(0..9).map(|i| line(&format!("x{i}"), "moved", 1)).collect::<String>()));
    home.record("moved/subagents/agent.jsonl", &line("y", "moved", 1));
    home.record("silent.jsonl", &line("z", "silent", 1));
    assert_eq!(messages(&home.scan()), pairs(&[("one@example.com", 4), ("two@example.com", 10)]));
}

#[test]
fn a_change_of_account_splits_the_session_and_only_new_bytes_are_read() {
    let home = Home::new();
    let mut engine = home.engine();
    let mut scan = || engine.scan(&HashMap::new(), &HashMap::new(), &now());
    let first = context("one@example.com", "a") + &line("m1", "a", 1);
    home.record("a.jsonl", &first);
    scan();
    // The unfinished line counts only once it is complete.
    let second = first + &line("m2", "a", 1);
    home.record("a.jsonl", &(second.clone() + "{\"type\":\"assis"));
    assert_eq!(messages(&scan()), pairs(&[("one@example.com", 2)]));
    home.record("a.jsonl", &(second + &context("two@example.com", "a") + &line("m3", "a", 1)));
    assert_eq!(messages(&scan()), pairs(&[("one@example.com", 2), ("two@example.com", 1)]));
}

#[test]
fn a_fork_leaves_old_messages_with_their_owner() {
    let home = Home::new();
    home.session("old", ONE, 1);
    home.session("fork", TWO, 2);
    let shared = line("m1", "old", 1) + &line("m2", "old", 1);
    home.record("old.jsonl", &shared);
    home.record("fork.jsonl", &(shared + &context("two@example.com", "fork") + &line("m3", "fork", 1)));
    assert_eq!(messages(&home.scan()), pairs(&[(ONE, 2), ("two@example.com", 1)]));
}

#[test]
fn history_outlives_its_record_and_a_rewritten_one_is_read_again() {
    let home = Home::new();
    home.record("a.jsonl", &(line("m1", "a", 1) + &line("m2", "a", 1)));
    home.record("b.jsonl", &line("m9", "b", 1));
    assert_eq!(home.scan().summary.total("all").messages, 3);
    std::fs::remove_file(home.0.join(".claude/projects/p/b.jsonl")).unwrap();
    home.record("a.jsonl", &(line("m1", "a", 1) + &line("n3", "a", 1) + &line("n4", "a", 1)));
    assert_eq!(home.scan().summary.total("all").messages, 5);
}

#[test]
fn a_damaged_history_is_set_aside() {
    let home = Home::new();
    home.record("a.jsonl", &line("m1", "a", 1));
    home.write("Gaugewell/history.bin", "damaged");
    assert_eq!(home.scan().summary.total("all").messages, 1);
    assert!(std::fs::read_dir(home.0.join("Gaugewell")).unwrap().flatten().any(|f| f.file_name().to_string_lossy().contains("unreadable-")));
}

#[test]
fn settings_name_an_account_before_its_first_message() {
    let home = Home::new();
    home.session("a", ONE, 1);
    home.record("a.jsonl", &line("m1", "a", 1));
    home.write(".claude.json", &format!(r#"{{"oauthAccount":{{"accountUuid":"{ONE}","emailAddress":"One@Example.com"}}}}"#));
    assert_eq!(messages(&home.scan()), pairs(&[("one@example.com", 1)]));
}

#[test]
fn periods_and_days_follow_the_local_calendar() {
    let home = Home::new();
    // 21:30 UTC is already the next day in Istanbul.
    home.record("a.jsonl", &["2026-12-29T21:30:00.000Z", "2026-12-29T20:30:00.000Z", "2026-12-23T22:00:00.000Z", "2026-12-23T20:00:00.000Z", "2026-09-01T20:59:59Z", "2026-09-01T21:00:00Z"]
        .iter().enumerate().map(|(i, t)| line_at(&format!("m{i}"), "a", 1, t)).collect::<String>());
    let summary = home.scan().summary;
    assert_eq!(["today", "week", "month", "all"].map(|p| summary.total(p).messages), [1, 3, 4, 6]);
    let days: Vec<(NaiveDate, i64)> = summary.days.iter().map(|d| (d.day, d.tokens.messages)).collect();
    let day = |m, d| NaiveDate::from_ymd_opt(2026, m, d).unwrap();
    assert_eq!(days, [(day(9, 2), 1), (day(12, 23), 1), (day(12, 24), 1), (day(12, 29), 1), (day(12, 30), 1)]);
    assert_eq!((day(12, 30) - day(9, 2)).num_days() + 1, CHART_DAYS as i64);
}

#[test]
fn a_typed_email_gives_way_to_the_real_one() {
    let home = Home::new();
    home.session("a", ONE, 1);
    home.session("b", TWO, 1);
    home.record("a.jsonl", &line("m1", "a", 1));
    home.record("b.jsonl", &line("m2", "b", 1));
    let typed = |id: &str, email: &str| HashMap::from([(id.to_string(), email.to_string())]);
    assert_eq!(messages(&home.engine().scan(&HashMap::new(), &typed(ONE, "typed@example.com"), &now())), pairs(&[(TWO, 1), ("typed@example.com", 1)]));
    home.record("a.jsonl", &(line("m1", "a", 1) + &context("real@example.com", "a") + &line("m3", "a", 1)));
    assert_eq!(messages(&home.engine().scan(&HashMap::new(), &typed(ONE, "typed@example.com"), &now())), pairs(&[(TWO, 1), ("real@example.com", 2)]));
    // An email that belongs to another account is not taken over.
    assert_eq!(messages(&home.engine().scan(&HashMap::new(), &typed(TWO, "real@example.com"), &now())), pairs(&[(TWO, 1), ("real@example.com", 2)]));
}
