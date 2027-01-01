//! Writes made-up records for trying the app: `cargo run --example fixture <folder>`.
use chrono::{Duration, Utc};
use std::fmt::Write;

fn main() {
    let folder = std::path::PathBuf::from(std::env::args().nth(1).expect("give a folder")).join(".claude").join("projects").join("demo");
    std::fs::create_dir_all(&folder).expect("the folder");
    for (number, email) in ["work@example.com", "me@example.com"].iter().enumerate() {
        let mut text = format!(r#"{{"type":"attachment","sessionId":"s{number}","attachment":{{"type":"session_context","context":{{"userEmail":"The user's email address is {email}."}}}}}}"#) + "\n";
        for day in (0..100 - 40 * number as i64).filter(|d| (d * 7 + number as i64) % 11 > 2 || *d == 0) {
            for part in 0..3 {
                let time = (Utc::now() - Duration::days(day) - Duration::seconds(part * 20)).format("%Y-%m-%dT%H:%M:%S.000Z");
                let size = (day * 37 + part * 11 + 20) % 90 + 10;
                writeln!(text, r#"{{"type":"assistant","sessionId":"s{number}","timestamp":"{time}","message":{{"id":"m{number}-{day}-{part}","model":"{}","usage":{{"input_tokens":{},"output_tokens":{},"cache_read_input_tokens":{},"cache_creation_input_tokens":{}}}}}}}"#,
                    if part == 2 { "claude-sonnet-5-6" } else { "claude-opus-5-6" }, size * 90, size * 2_000, size * 900_000, size * 30_000).expect("text");
            }
        }
        std::fs::write(folder.join(format!("s{number}.jsonl")), text).expect("a record");
    }
}
