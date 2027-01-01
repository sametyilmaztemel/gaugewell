use crate::desktop::DesktopReader;
use crate::ledger::Ledger;
use crate::names::Names;
use crate::paths::{children, name, Paths};
use crate::summary::Summary;
use crate::transcript::{self, Chunk};
use chrono::{DateTime, TimeZone};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

pub struct Reading {
    pub summary: Summary,
    /// Email by account id, as far as known.
    pub emails: HashMap<String, String>,
    /// The part of `emails` that Claude Code's settings or a sign-in state outright.
    pub proven: HashMap<String, String>,
    pub problem: Option<String>,
}

/// Reads only new bytes after the first run.
pub struct Engine {
    paths: Paths,
    desktop: DesktopReader,
    ledger: Option<Ledger>,
    unsaved: bool,
    saved_at: Option<Instant>,
}

struct Work { key: String, path: PathBuf, from: u64, tail: Option<u64>, email: Option<String> }

impl Engine {
    pub fn new(paths: Paths) -> Engine { Engine { paths, desktop: DesktopReader::default(), ledger: None, unsaved: false, saved_at: None } }

    fn file(&self) -> PathBuf { self.paths.data.join("history.bin") }

    /// `known` names accounts by id from sign-ins made here, `typed` from what the user entered.
    pub fn scan<Tz: TimeZone>(&mut self, known: &HashMap<String, String>, typed: &HashMap<String, String>, now: &DateTime<Tz>) -> Reading {
        let mut ledger = match self.ledger.take().map_or_else(|| Ledger::load(&self.file()), Ok) {
            Ok(ledger) => ledger,
            // The ledger stays unset, so nothing is saved and the next scan tries again.
            Err(error) => return Reading { summary: Summary::default(), emails: HashMap::new(), proven: HashMap::new(), problem: Some(format!("The history could not be read and was left as it is: {error}")) },
        };
        self.unsaved |= self.desktop.update_owners(&self.paths.desktop_parents, &mut ledger);
        let mut work = vec![];
        for (index, root) in self.paths.claude.iter().enumerate() {
            let root = root.join("projects");
            let mut files = vec![];
            collect(&root, String::new(), 0, &mut files);
            for (key, size) in files {
                let path = root.join(&key);
                // Folders after the first get a name that no project can have.
                let key = if index == 0 { key } else { format!("{key}?{:x}", crate::fnv1a(root.to_string_lossy().as_bytes())) };
                let known = ledger.files.get(&key);
                let offset = known.map_or(0, |r| r.offset);
                if size > offset { work.push(Work { path, from: offset, tail: known.and_then(|r| r.tail), email: known.and_then(|r| r.email.clone()), key }); }
                else if size < offset { work.push(Work { key, path, from: 0, tail: None, email: None }); }
            }
        }
        for (item, chunk) in work.iter().zip(read(&work)) {
            let Some(chunk) = chunk.filter(|c| ledger.files.get(&item.key).is_none_or(|r| r.offset != c.offset)) else { continue };
            ledger.add(chunk, &item.key);
            self.unsaved = true;
        }
        let mut folders = vec![self.paths.home.clone()];
        folders.extend(self.paths.claude.iter().cloned());
        let mut proven = known.clone();
        proven.extend(self.desktop.saved_emails(&folders));
        let names = Names::new(&ledger, &proven, typed);
        let summary = Summary::new(&ledger, &names, now);
        self.ledger = Some(ledger);
        let due = self.saved_at.is_none_or(|t| t.elapsed() > Duration::from_secs(300)) || !self.file().exists();
        let problem = if due { self.save().err().map(|e| format!("The history could not be saved: {e}")) } else { None };
        Reading { summary, emails: names.emails, proven, problem }
    }

    pub fn save(&mut self) -> std::io::Result<()> {
        if let (true, Some(ledger)) = (self.unsaved, &self.ledger) {
            ledger.save(&self.file())?;
            self.unsaved = false;
            self.saved_at = Some(Instant::now());
        }
        Ok(())
    }
}

/// Every `.jsonl` below `folder`, without following links.
fn collect(folder: &Path, prefix: String, depth: usize, found: &mut Vec<(String, u64)>) {
    if depth > 12 { return; }
    for path in children(folder) {
        let Ok(info) = std::fs::symlink_metadata(&path) else { continue };
        let key = format!("{prefix}{}", name(&path));
        if info.is_dir() { collect(&path, key + "/", depth + 1, found); }
        else if info.is_file() && key.ends_with(".jsonl") { found.push((key, info.len())); }
    }
}

fn read(work: &[Work]) -> Vec<Option<Chunk>> {
    let (next, results) = (AtomicUsize::new(0), Mutex::new(work.iter().map(|_| None).collect::<Vec<_>>()));
    let threads = std::thread::available_parallelism().map_or(2, |n| n.get() / 2).max(2).min(work.len().max(1));
    std::thread::scope(|scope| {
        for _ in 0..threads {
            scope.spawn(|| loop {
                let index = next.fetch_add(1, Ordering::Relaxed);
                let Some(item) = work.get(index) else { return };
                let chunk = transcript::parse(&item.path, item.from, item.tail, item.email.clone()).ok();
                results.lock().unwrap()[index] = chunk;
            });
        }
    });
    results.into_inner().unwrap()
}
