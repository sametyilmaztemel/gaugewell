//! Plays `claude` and `codex` for trying the app without accounts. Like the real ones, it stays open after an answer.
use std::io::BufRead;

fn main() {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let now = chrono::Utc::now().timestamp();
    match arguments.first().map(String::as_str) {
        Some("auth") => println!(r#"{{"loggedIn":true,"email":"work@example.com","orgName":"Example","subscriptionType":"max"}}"#),
        Some("app-server") => for line in std::io::stdin().lock().lines().map_while(Result::ok) {
            if line.contains("account/read") { println!(r#"{{"id":2,"result":{{"account":{{"email":"me@example.com","planType":"plus"}}}}}}"#); }
            if line.contains("rateLimits") { println!(r#"{{"id":2,"result":{{"rateLimits":{{"planType":"plus","primary":{{"usedPercent":42,"windowDurationMins":300,"resetsAt":{}}},"secondary":{{"usedPercent":6,"windowDurationMins":10080,"resetsAt":{}}}}}}}}}"#, now + 9_000, now + 300_000); }
        },
        _ => {
            let settings = arguments.iter().position(|a| a == "--settings").and_then(|i| arguments.get(i + 1)).and_then(|p| std::fs::read_to_string(p).ok());
            assert!(settings.is_some_and(|s| s.contains("disableAllHooks")), "hooks are not switched off");
            let mut line = String::new();
            std::io::stdin().lock().read_line(&mut line).expect("a request");
            println!(r#"{{"type":"control_response","response":{{"subtype":"success","response":{{"subscription_type":"max","rate_limits":{{"five_hour":{{"utilization":37,"resets_at":{}}},"seven_day":{{"utilization":64,"resets_at":{}}}}}}}}}}}"#, now + 7_000, now + 200_000);
            std::thread::sleep(std::time::Duration::from_secs(120));
        }
    }
}
