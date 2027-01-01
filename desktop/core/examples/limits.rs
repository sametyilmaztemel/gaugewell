//! Prints the accounts that are already signed in on this computer, with their limits.
use gaugewell_core::{center::{Center, Vault}, paths::Paths, Problem};

struct NoVault;
impl Vault for NoVault {
    fn save(&self, _: &str, _: &str) -> Result<(), Problem> { Err(Problem::new("no store here")) }
    fn load(&self, _: &str) -> Result<String, Problem> { Err(Problem::new("no store here")) }
    fn remove(&self, _: &str) {}
}

fn main() {
    let mut paths = Paths::detect().expect("no home folder");
    paths.data = std::env::args().nth(1).expect("give a folder for the account list").into();
    let center = Center::new(paths, Box::new(NoVault));
    center.refresh(true, chrono::Utc::now());
    println!("{}", serde_json::to_string_pretty(&center.list()).expect("plain data"));
}
