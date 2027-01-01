use crate::desktop::{stem, Owner};
use crate::ledger::{Ledger, Record};
use std::collections::{HashMap, HashSet};

/// Turns account ids into emails. The email in a record is the account that paid for the message:
/// a session's folder shows only where the session is now.
pub struct Names {
    /// Email by session, for records of the session that do not name one.
    pub sessions: HashMap<String, String>,
    /// Email by account id.
    pub emails: HashMap<String, String>,
}

impl Names {
    /// `typed` was entered by hand for accounts that nothing else names.
    pub fn new(ledger: &Ledger, proven: &HashMap<String, String>, typed: &HashMap<String, String>) -> Names {
        let mut found: HashMap<String, HashMap<String, usize>> = HashMap::new();
        for (path, record) in &ledger.files {
            for email in record.entries.iter().filter_map(|e| ledger.email(e.email)) {
                let counts = match found.get_mut(session(path, record, &ledger.owners)) {
                    Some(counts) => counts,
                    None => found.entry(session(path, record, &ledger.owners).into()).or_default(),
                };
                match counts.get_mut(email) { Some(n) => *n += 1, None => { counts.insert(email.into(), 1); } }
            }
        }
        let sessions: HashMap<String, String> = found.into_iter().filter_map(|(s, counts)| Some((s, most(counts)?))).collect();
        // One vote per session, so that a single huge session that changed hands cannot decide.
        let mut votes: HashMap<String, HashMap<String, usize>> = HashMap::new();
        let taken: HashSet<&String> = proven.values().collect();
        for (session, email) in &sessions {
            let Some(owner) = ledger.owners.get(session) else { continue };
            // An email already proven for one id cannot belong to another: that session was moved.
            if proven.get(&owner.account) == Some(email) || !taken.contains(email) {
                *votes.entry(owner.account.clone()).or_default().entry(email.clone()).or_default() += 1;
            }
        }
        let mut emails: HashMap<String, String> = votes.into_iter().filter_map(|(id, counts)| Some((id, most(counts)?))).collect();
        emails.extend(proven.clone());
        // Any real evidence wins, and an email that belongs to another id is not taken over.
        for (id, email) in typed {
            if !emails.contains_key(id) && !emails.values().any(|e| e == email) { emails.insert(id.clone(), email.clone()); }
        }
        Names { sessions, emails }
    }

    pub fn name<'a>(&'a self, account: &'a str) -> &'a str { self.emails.get(account).map_or(account, String::as_str) }
}

/// A fork starts with lines copied from the old session, old id included, so a known file name comes first.
pub fn session<'a>(path: &'a str, record: &'a Record, owners: &HashMap<String, Owner>) -> &'a str {
    let name = stem(path);
    if owners.contains_key(name) { name } else { record.session.as_deref().unwrap_or(name) }
}

/// The account of a record's session. Subagent records carry the parent's session id, remote ones sit in `ssh-<parent id>/`.
pub fn owner<'a>(path: &str, record: &Record, owners: &'a HashMap<String, Owner>) -> Option<&'a Owner> {
    let parts: Vec<&str> = path.split('/').collect();
    let mut candidates = vec![session(path, record, owners)];
    candidates.extend(parts[0].strip_prefix("ssh-"));
    if parts.len() > 1 { candidates.push(stem(parts[1])); }
    candidates.into_iter().find_map(|id| owners.get(id))
}

fn most(counts: HashMap<String, usize>) -> Option<String> {
    counts.into_iter().max_by(|a, b| a.1.cmp(&b.1).then_with(|| b.0.cmp(&a.0))).map(|(email, _)| email)
}
