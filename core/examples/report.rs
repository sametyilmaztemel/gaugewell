//! Prints the totals as JSON: `cargo run --release --example report [folder for the history]`.
use gaugewell_core::{engine::Engine, paths::Paths};

fn main() {
    let mut paths = Paths::detect().expect("no home folder");
    if let Some(folder) = std::env::args().nth(1) { paths.data = folder.into(); }
    let started = std::time::Instant::now();
    let mut engine = Engine::new(paths);
    let reading = engine.scan(&Default::default(), &Default::default(), &chrono::Local::now());
    eprintln!("{:?}, problem: {:?}", started.elapsed(), reading.problem);
    println!("{}", serde_json::to_string_pretty(&reading.summary).expect("plain data"));
}
