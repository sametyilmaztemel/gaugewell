use crate::ledger::Ledger;
use crate::paths::{children, name};
use crate::transcript::address;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::time::SystemTime;

/// The account that a Claude Desktop session belongs to.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Owner { pub account: String, pub created: f64 }

/// Reads only Claude Desktop's session metadata, and the account id and email in Claude Code's own settings.
/// Never opens cookies, sign-in caches or credentials.
#[derive(Default)]
pub struct DesktopReader { seen: HashMap<PathBuf, SystemTime>, saved: HashMap<String, String> }

pub(crate) fn object(path: &Path) -> Option<Value> { serde_json::from_slice(&std::fs::read(path).ok()?).ok().filter(Value::is_object) }

fn is_id(text: &str) -> bool { uuid::Uuid::parse_str(text).is_ok() }

impl DesktopReader {
    fn is_new(&mut self, path: &Path) -> bool {
        let Ok(time) = std::fs::metadata(path).and_then(|m| m.modified()) else { return false };
        self.seen.insert(path.into(), time) != Some(time)
    }

    /// Session files live in `<profile>/claude-code-sessions/<account>/<organization>/`. Returns whether anything changed.
    pub fn update_owners(&mut self, parents: &[PathBuf], ledger: &mut Ledger) -> bool {
        let mut changed = false;
        let profiles = parents.iter().flat_map(|p| children(p)).filter(|p| name(p).starts_with("Claude"));
        for account in profiles.flat_map(|p| children(&p.join("claude-code-sessions"))).filter(|p| is_id(&name(p))) {
            for file in children(&account).iter().flat_map(|organization| children(organization)) {
                if file.extension().is_none_or(|e| e != "json") || !self.is_new(&file) { continue; }
                let Some(session) = object(&file).filter(|s| s.get("sessionId").is_some()) else { self.seen.remove(&file); continue };
                let created = session["createdAt"].as_f64().unwrap_or(0.0);
                for id in transcript_ids(&session) {
                    if ledger.owners.get(&id).is_some_and(|known| known.created <= created) { continue; }
                    ledger.owners.insert(id, Owner { account: name(&account), created });
                    changed = true;
                }
            }
        }
        changed
    }

    /// Email by account id from `.claude.json` and the copies kept beside it, so that a new account has its email before its first message.
    pub fn saved_emails(&mut self, folders: &[PathBuf]) -> HashMap<String, String> {
        for file in folders.iter().flat_map(|f| children(f)).filter(|p| name(p).starts_with(".claude.json")) {
            if !self.is_new(&file) { continue; }
            let Some(settings) = object(&file) else { continue };
            let account = &settings["oauthAccount"];
            let (Some(id), Some(email)) = (account["accountUuid"].as_str().filter(|id| is_id(id)), account["emailAddress"].as_str().and_then(address)) else { continue };
            // A change of account must not forget the previous one, so nothing is removed here.
            if name(&file) == ".claude.json" || !self.saved.contains_key(id) { self.saved.insert(id.into(), email); }
        }
        self.saved.clone()
    }
}

fn transcript_ids(session: &Value) -> HashSet<String> {
    let mut ids: HashSet<String> = ["cliSessionId", "lastAssistantCliSessionId"].iter().filter_map(|k| session[k].as_str()).map(str::to_owned).collect();
    for key in ["priorCliSessionIds", "priorRemoteCliSessionIds"] {
        ids.extend(session[key].as_array().into_iter().flatten().filter_map(|v| v.as_str()).map(str::to_owned));
    }
    if let Some(remote) = session["sshRemoteTranscriptPath"].as_str() { ids.insert(stem(remote).into()); }
    ids
}

/// The file name without its folder and last extension. Works on "/" paths on every system.
pub(crate) fn stem(path: &str) -> &str {
    let name = path.rsplit('/').next().unwrap_or(path);
    name.rsplit_once('.').map_or(name, |(stem, _)| stem)
}
