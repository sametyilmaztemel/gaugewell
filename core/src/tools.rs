//! The vendors' own command-line tools. They sign in, keep and renew the credentials.
//! This app names a folder per account and reads what they print.
use crate::paths::{children, name, Paths};
use serde_json::Value;
use std::collections::HashMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::time::{Duration, Instant, SystemTime};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Tool { Claude, Codex }

impl Tool {
    pub fn title(self) -> &'static str { match self { Tool::Claude => "Claude Code", Tool::Codex => "Codex" } }
    fn program(self) -> &'static str { match self { Tool::Claude => "claude", Tool::Codex => "codex" } }
    fn variable(self) -> &'static str { match self { Tool::Claude => "CLAUDE_CONFIG_DIR", Tool::Codex => "CODEX_HOME" } }

    pub fn candidates(self, paths: &Paths) -> Vec<PathBuf> {
        let program = self.program();
        let file = format!("{program}{}", std::env::consts::EXE_SUFFIX);
        let mut found = vec![paths.home.join(".local").join("bin").join(&file)];
        if cfg!(windows) {
            if let Some(npm) = dirs::config_dir().map(|d| d.join("npm")) {
                if self == Tool::Claude { found.push(npm.join("node_modules").join("@anthropic-ai").join("claude-code").join("bin").join(&file)); }
                found.push(npm.join(format!("{program}.cmd")));
            }
            if let Some(local) = dirs::data_local_dir() { found.push(local.join("Microsoft").join("WinGet").join("Links").join(&file)); }
        } else {
            if self == Tool::Codex && cfg!(target_os = "macos") {
                found.extend(["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex", "/Applications/Codex.app/Contents/Resources/codex"].map(PathBuf::from));
            }
            found.extend(["/opt/homebrew/bin", "/home/linuxbrew/.linuxbrew/bin", "/usr/local/bin", "/usr/bin"].map(|folder| Path::new(folder).join(program)));
            // An app started from the desktop does not get the PATH of a shell, where these add themselves.
            found.extend(nodes(&paths.home).iter().map(|folder| folder.join(program)));
            found.extend([".npm-global/bin", ".volta/bin", ".bun/bin"].map(|folder| paths.home.join(folder).join(program)));
        }
        for folder in std::env::var_os("PATH").iter().flat_map(std::env::split_paths).filter(|f| f.is_absolute()) {
            found.push(folder.join(&file));
            if cfg!(windows) { found.push(folder.join(format!("{program}.cmd"))); }
        }
        // Claude Desktop keeps its copy of Claude Code in each profile.
        if self == Tool::Claude {
            let inside = if cfg!(target_os = "macos") { PathBuf::from("claude.app/Contents/MacOS/claude") } else { PathBuf::from(&file) };
            let profiles = paths.desktop_parents.iter().flat_map(|p| children(p)).filter(|p| name(p).starts_with("Claude"));
            for mut versions in profiles.flat_map(|p| [children(&p.join("claude-code")), children(&p.join("claude-code-fixed"))]) {
                versions.sort_by_key(|v| std::cmp::Reverse(numbers(&name(v))));
                for version in versions {
                    found.push(version.join(&inside));
                    found.extend(children(&version).into_iter().map(|c| c.join(&inside)));
                }
            }
        }
        found
    }

    /// The first copy that is really the vendor's.
    pub fn locate(self, paths: &Paths) -> Option<PathBuf> { self.candidates(paths).into_iter().find(|p| p.is_file() && (!paths.checks_tools || self.is_genuine(p))) }

    /// On macOS every copy carries its vendor's signature. Remembered until the file changes, because checking takes a moment.
    fn is_genuine(self, path: &Path) -> bool {
        if !cfg!(target_os = "macos") { return true; }
        static CHECKED: Mutex<Option<HashMap<PathBuf, (SystemTime, bool)>>> = Mutex::new(None);
        let Ok(path) = path.canonicalize() else { return false };
        let Ok(changed) = std::fs::metadata(&path).and_then(|m| m.modified()) else { return false };
        if let Some((_, genuine)) = CHECKED.lock().unwrap().get_or_insert_default().get(&path).filter(|(time, _)| *time == changed) { return *genuine; }
        let team = match self { Tool::Claude => "Q6L2SF6YDW", Tool::Codex => "2DC432GLL2" };
        let mut command = Command::new("/usr/bin/codesign");
        command.args(["--verify", "--ignore-resources", &format!("-R=anchor apple generic and certificate leaf[subject.OU] = \"{team}\"")]).arg(&path);
        let genuine = run(command, Duration::from_secs(20), None).is_some_and(|(code, _)| code == 0);
        CHECKED.lock().unwrap().get_or_insert_default().insert(path, (changed, genuine));
        genuine
    }
}

/// The programs of each Node version that nvm has installed, newest first.
fn nodes(home: &Path) -> Vec<PathBuf> {
    let mut found = children(&home.join(".nvm/versions/node"));
    found.sort_by_key(|n| std::cmp::Reverse(numbers(name(n).trim_start_matches('v'))));
    found.iter().map(|n| n.join("bin")).collect()
}

fn numbers(version: &str) -> Vec<u64> { version.split('.').map(|n| n.parse().unwrap_or(0)).collect() }

/// Ends a tool from another thread.
#[derive(Clone, Default)]
pub struct Stop(Arc<AtomicBool>);
impl Stop {
    pub fn stop(&self) { self.0.store(true, Ordering::SeqCst); }
    pub fn is_stopped(&self) -> bool { self.0.load(Ordering::SeqCst) }
}

/// A tool for one account.
pub struct Session {
    pub tool: Tool,
    pub program: PathBuf,
    /// The account's own folder. Without one, the sign-in that the tool already has on this computer is used.
    pub folder: Option<PathBuf>,
    /// Where the tool runs, so that no project's settings apply.
    pub work: PathBuf,
    pub home: PathBuf,
}

impl Session {
    fn command(&self, arguments: &[&str]) -> Command {
        let mut command = Command::new(&self.program);
        command.args(arguments).current_dir(self.folder.as_ref().unwrap_or(&self.work));
        // A key exported in a shell must not stand in for the account.
        for (key, _) in std::env::vars_os() {
            let text = key.to_string_lossy().to_uppercase();
            if ["ANTHROPIC", "CLAUDE", "OPENAI", "CODEX"].iter().any(|p| text.starts_with(p)) && text != "CLAUDE_CODE_GIT_BASH_PATH" && !(self.folder.is_none() && text == self.tool.variable()) { command.env_remove(key); }
        }
        if let Some(folder) = &self.folder { command.env(self.tool.variable(), folder); }
        // A tool from npm is a script that looks for `node`, which is beside it or comes from nvm.
        if let (false, Some(folder)) = (cfg!(windows), self.program.parent()) {
            let path = std::env::var_os("PATH").unwrap_or_default();
            if let Ok(path) = std::env::join_paths(std::iter::once(folder.to_path_buf()).chain(std::env::split_paths(&path)).chain(nodes(&self.home))) { command.env("PATH", path); }
        }
        command.env("DISABLE_AUTOUPDATER", "1").stderr(Stdio::null());
        quiet(&mut command);
        command
    }

    /// Claude Code's settings of this account, which name its email and id.
    pub fn settings_file(&self) -> PathBuf {
        let moved = self.folder.clone().or_else(|| std::env::var_os(self.tool.variable()).map(PathBuf::from));
        moved.unwrap_or_else(|| self.home.clone()).join(".claude.json")
    }

    pub(crate) fn quiet_settings(&self) -> Option<String> {
        let path = self.work.join("no-hooks.json");
        let text = br#"{"disableAllHooks":true}"#;
        if std::fs::read(&path).ok().as_deref() != Some(text) { std::fs::write(&path, text).ok()?; }
        Some(path.to_str()?.into())
    }

    pub fn run(&self, arguments: &[&str], timeout: Duration, stop: Option<&Stop>) -> Option<(i32, String)> { run(self.command(arguments), timeout, stop) }

    /// Sends JSON lines and returns the first answer that `accepts` takes, then ends the tool.
    pub fn ask(&self, arguments: &[&str], lines: &[Value], timeout: Duration, accepts: impl Fn(&Value) -> bool) -> Option<Value> {
        let mut child = self.command(arguments).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().ok()?;
        let (mut input, output) = (child.stdin.take()?, child.stdout.take()?);
        let (send, receive) = mpsc::channel();
        std::thread::spawn(move || for line in BufReader::new(output).split(b'\n').map_while(Result::ok) { if send.send(line).is_err() { return; } });
        let end = Instant::now() + timeout;
        let sent = lines.iter().all(|line| writeln!(input, "{line}").is_ok()) && input.flush().is_ok();
        let mut answer = None;
        while sent && answer.is_none() {
            let Ok(line) = receive.recv_timeout(end.saturating_duration_since(Instant::now())) else { break };
            answer = serde_json::from_slice::<Value>(&line).ok().filter(|v| accepts(v));
        }
        drop(input);
        finish(&mut child);
        answer
    }
}

/// Runs a command to its end. Returns its exit code and what it printed.
pub(crate) fn run(mut command: Command, timeout: Duration, stop: Option<&Stop>) -> Option<(i32, String)> {
    quiet(&mut command);
    let mut child = command.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().ok()?;
    let mut output = child.stdout.take()?;
    let (send, receive) = mpsc::channel::<Vec<u8>>();
    std::thread::spawn(move || {
        let mut block = vec![0u8; 16_384];
        while let Ok(count @ 1..) = output.read(&mut block) { if send.send(block[..count].to_vec()).is_err() { return; } }
    });
    let end = Instant::now() + timeout;
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if Instant::now() < end && !stop.is_some_and(Stop::is_stopped) => std::thread::sleep(Duration::from_millis(50)),
            _ => { finish(&mut child); return None; }
        }
    };
    // A browser that the tool started can hold the pipe open after the tool is gone.
    let (mut data, end) = (vec![], Instant::now() + Duration::from_secs(3));
    while let Ok(part) = receive.recv_timeout(end.saturating_duration_since(Instant::now())) { data.extend(part); }
    Some((status.code().unwrap_or(-1), String::from_utf8_lossy(&data).into_owned()))
}

/// No console window on Windows, and a group of its own elsewhere, so that everything it starts can be ended with it.
fn quiet(command: &mut Command) {
    #[cfg(windows)]
    std::os::windows::process::CommandExt::creation_flags(command, 0x0800_0000);
    #[cfg(unix)]
    std::os::unix::process::CommandExt::process_group(command, 0);
    #[cfg(target_os = "linux")]
    {
        let own: Vec<_> = command.get_envs().map(|(name, _)| name.to_owned()).collect();
        for (key, value) in appimage_changes().into_iter().filter(|(key, _)| !own.contains(key)) {
            match value { Some(value) => command.env(key, value), None => command.env_remove(key) };
        }
    }
}

/// What has to change in the environment of an AppImage before another program gets it.
#[cfg(target_os = "linux")]
fn appimage_changes() -> Vec<(std::ffi::OsString, Option<std::ffi::OsString>)> {
    let (Some(folder), Some(_)) = (std::env::var_os("APPDIR"), std::env::var_os("APPIMAGE")) else { return vec![] };
    std::env::vars_os().filter_map(|(key, value)| {
        let new = outside(&key.to_string_lossy(), &value, Path::new(&folder));
        (new.as_ref() != Some(&value)).then_some((key, new))
    }).collect()
}

/// For the moment before an AppImage starts itself again: the new one must not look for its libraries in the old one.
pub fn leave_appimage() {
    #[cfg(target_os = "linux")]
    for (key, value) in appimage_changes() {
        match value { Some(value) => std::env::set_var(key, value), None => std::env::remove_var(key) }
    }
}

/// An AppImage points its own process at the libraries it carries. Other programs, such as the browser for a sign-in, need the system's.
#[cfg_attr(not(target_os = "linux"), allow(dead_code))]
fn outside(name: &str, value: &std::ffi::OsStr, folder: &Path) -> Option<std::ffi::OsString> {
    if ["APPDIR", "APPIMAGE", "ARGV0", "OWD", "GDK_BACKEND", "GTK_THEME"].contains(&name) { return None; }
    let all: Vec<PathBuf> = std::env::split_paths(value).collect();
    if !all.iter().any(|p| p.starts_with(folder)) { return Some(value.into()); }
    let rest: Vec<PathBuf> = all.into_iter().filter(|p| !p.as_os_str().is_empty() && !p.starts_with(folder)).collect();
    if rest.is_empty() { None } else { std::env::join_paths(rest).ok() }
}

/// Every process on Linux: its id, its parent's id and its name.
#[cfg(unix)]
fn processes() -> Vec<(u32, u32, String)> {
    children(Path::new("/proc")).iter().filter_map(|folder| {
        let id = name(folder).parse().ok()?;
        let text = std::fs::read_to_string(folder.join("stat")).ok()?;
        // The name is in brackets and may hold brackets itself.
        let (start, end) = (text.find('(')?, text.rfind(')')?);
        Some((id, text[end + 1..].split_whitespace().nth(1)?.parse().ok()?, text[start + 1..end].into()))
    }).collect()
}

/// A tool and what it started, without the browser it opened for a sign-in. On Linux that browser belongs to the tool's group.
#[cfg(unix)]
fn family(root: u32, all: &[(u32, u32, String)]) -> Vec<u32> {
    let mut found = vec![root];
    let mut next = 0;
    while next < found.len() {
        let parent = found[next];
        found.extend(all.iter().filter(|(id, of, name)| *of == parent && *id != root && !["xdg-open", "gio", "gvfs-open", "kde-open", "kde-open5", "x-www-browser", "sensible-browse", "www-browser", "wslview"].contains(&name.as_str())).map(|(id, _, _)| *id));
        next += 1;
    }
    found
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    #[test]
    fn a_browser_outlives_the_tool_that_opened_it() {
        let all: Vec<(u32, u32, String)> = [(10, 1, "node"), (11, 10, "codex"), (12, 11, "xdg-open"), (13, 12, "firefox"), (14, 11, "helper"), (20, 1, "other")].map(|(a, b, c)| (a, b, c.into())).into();
        assert_eq!(family(10, &all), [10, 11, 14]);
    }
    #[test]
    fn other_programs_do_not_get_the_libraries_of_an_appimage() {
        let clean = |name: &str, value: &str| outside(name, value.as_ref(), Path::new("/tmp/.mount_G")).map(|v| v.into_string().unwrap());
        assert_eq!(clean("LD_LIBRARY_PATH", "/tmp/.mount_G/usr/lib:/opt/x:"), Some("/opt/x".into()));
        assert_eq!(clean("GIO_MODULE_DIR", "/tmp/.mount_G/usr/lib/gio"), None);
        assert_eq!((clean("LANG", "tr_TR.UTF-8"), clean("GDK_BACKEND", "x11")), (Some("tr_TR.UTF-8".into()), None));
    }
}

/// Ends the tool with everything it started.
fn finish(child: &mut Child) {
    if !matches!(child.try_wait(), Ok(Some(_))) {
        #[cfg(windows)]
        {
            let mut kill = Command::new("taskkill");
            kill.args(["/T", "/F", "/PID", &child.id().to_string()]).stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
            quiet(&mut kill);
            let _ = kill.status();
        }
        #[cfg(unix)]
        {
            let targets = if cfg!(target_os = "linux") { family(child.id(), &processes()).iter().map(u32::to_string).collect() } else { vec![format!("-{}", child.id())] };
            let mut kill = Command::new("/bin/kill");
            kill.args(["-TERM", "--"]).args(&targets).stderr(Stdio::null());
            quiet(&mut kill);
            let _ = kill.status();
            let end = Instant::now() + Duration::from_secs(2);
            while Instant::now() < end && matches!(child.try_wait(), Ok(None)) { std::thread::sleep(Duration::from_millis(20)); }
        }
        let _ = child.kill();
    }
    let _ = child.wait();
}
