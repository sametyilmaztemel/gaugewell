//! What Gaugewell knows without a window: token counts from local records, limits and balances.
pub mod center;
pub mod clients;
pub mod desktop;
pub mod engine;
pub mod ledger;
pub mod names;
pub mod pace;
pub mod paths;
pub mod profiles;
pub mod server;
pub mod summary;
pub mod tools;
pub mod trail;
pub mod transcript;

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Tokens {
    pub input: i64,
    pub output: i64,
    pub cache_read: i64,
    pub cache_write: i64,
    pub messages: i64,
}

impl Tokens {
    pub fn total(&self) -> i64 { self.input + self.output + self.cache_read + self.cache_write }
}

impl std::ops::AddAssign for Tokens {
    fn add_assign(&mut self, other: Tokens) {
        self.input += other.input;
        self.output += other.output;
        self.cache_read += other.cache_read;
        self.cache_write += other.cache_write;
        self.messages += other.messages;
    }
}

/// An error in words for the user.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Problem { pub message: String, pub needs_login: bool }

impl Problem {
    pub fn new(message: impl Into<String>) -> Self { Problem { message: message.into(), needs_login: false } }
    pub fn login(message: impl Into<String>) -> Self { Problem { message: message.into(), needs_login: true } }
}

impl std::fmt::Display for Problem {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result { f.write_str(&self.message) }
}
impl std::error::Error for Problem {}

/// Stable across launches, unlike the standard hasher.
pub(crate) fn fnv1a(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0xcbf2_9ce4_8422_2325, |hash, byte| (hash ^ u64::from(*byte)).wrapping_mul(0x0000_0100_0000_01b3))
}

/// Writes beside the file first, so that a crash never leaves half of it.
pub fn save_file(path: &std::path::Path, data: &[u8]) -> std::io::Result<()> {
    if let Some(folder) = path.parent() { std::fs::create_dir_all(folder)?; }
    let fresh = path.with_extension("new");
    {
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create(true).truncate(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        let mut file = options.open(&fresh)?;
        std::io::Write::write_all(&mut file, data)?;
        file.sync_all()?;
    }
    std::fs::rename(&fresh, path)
}

pub(crate) use save_file as write_atomic;

/// Moves a file that cannot be read out of the way instead of overwriting it.
pub(crate) fn set_aside(path: &std::path::Path) -> std::io::Result<()> {
    std::fs::rename(path, path.with_extension(format!("unreadable-{}", chrono::Utc::now().timestamp())))
}
