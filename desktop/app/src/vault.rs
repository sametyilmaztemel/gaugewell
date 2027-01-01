use gaugewell_core::{center::Vault, Problem};
use keyring::{Entry, Error};

/// The Credential Manager on Windows, the Keychain on macOS.
pub struct SystemVault;

fn entry(id: &str) -> Result<Entry, Problem> { Entry::new("Gaugewell", id).map_err(failed) }
fn failed(error: Error) -> Problem {
    match error { Error::NoEntry => Problem::login("The API key is missing. Add it again"), other => Problem::new(format!("The system's key store did not answer: {other}")) }
}

impl Vault for SystemVault {
    fn save(&self, id: &str, key: &str) -> Result<(), Problem> { entry(id)?.set_password(key).map_err(failed) }
    fn load(&self, id: &str) -> Result<String, Problem> { entry(id)?.get_password().map_err(failed) }
    fn remove(&self, id: &str) { if let Ok(entry) = entry(id) { let _ = entry.delete_credential(); } }
}

#[cfg(all(test, windows))]
mod tests {
    use super::*;

    #[test]
    fn keys_are_kept_and_removed() {
        let id = "gaugewell-test";
        SystemVault.save(id, "first").unwrap();
        SystemVault.save(id, "second").unwrap();
        assert_eq!(SystemVault.load(id).unwrap(), "second");
        SystemVault.remove(id);
        assert!(SystemVault.load(id).unwrap_err().needs_login);
    }
}
