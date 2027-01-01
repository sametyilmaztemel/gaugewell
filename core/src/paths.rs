use std::path::{Path, PathBuf};

/// Where everything lives on this computer.
#[derive(Debug, Clone)]
pub struct Paths {
    pub home: PathBuf,
    /// Claude Code's folders. Each holds `projects/`.
    pub claude: Vec<PathBuf>,
    /// Folders that may hold Claude Desktop profiles, named "Claude…".
    pub desktop_parents: Vec<PathBuf>,
    /// This app's own files. Not "Gaugewell": that is where Windows installs the program.
    pub data: PathBuf,
    /// Whether only tools with their vendor's signature are run. Tests play them with scripts.
    pub checks_tools: bool,
}

impl Paths {
    /// `GAUGEWELL_HOME` puts everything under one folder, for tests and screenshots.
    pub fn detect() -> Option<Paths> {
        if let Some(home) = std::env::var_os("GAUGEWELL_HOME") { return Some(Paths::under(Path::new(&home))); }
        let home = dirs::home_dir()?;
        let mut claude = vec![home.join(".claude")];
        if let Some(moved) = std::env::var_os("CLAUDE_CONFIG_DIR").map(PathBuf::from) {
            if !claude.contains(&moved) { claude.push(moved); }
        }
        // On Windows: Roaming and Local, and the copies that a packaged app gets of both.
        let mut parents: Vec<PathBuf> = [dirs::config_dir(), dirs::data_local_dir()].into_iter().flatten().collect();
        if cfg!(windows) {
            if let Some(local) = dirs::data_local_dir() {
                for package in children(&local.join("Packages")).into_iter().filter(|p| name(p).starts_with("Claude")) {
                    parents.extend([package.join("LocalCache").join("Roaming"), package.join("LocalCache").join("Local")]);
                }
            }
        }
        parents.dedup();
        Some(Paths { home, claude, desktop_parents: parents, data: dirs::data_local_dir()?.join("app.gaugewell.desktop"), checks_tools: true })
    }

    pub fn under(home: &Path) -> Paths {
        Paths { home: home.into(), claude: vec![home.join(".claude")], desktop_parents: vec![home.join("Desktop profiles")], data: home.join("Gaugewell"), checks_tools: false }
    }
}

pub(crate) fn children(folder: &Path) -> Vec<PathBuf> {
    let mut found: Vec<PathBuf> = std::fs::read_dir(folder).into_iter().flatten().flatten().map(|entry| entry.path()).collect();
    found.sort();
    found
}

pub(crate) fn name(path: &Path) -> String { path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default() }
