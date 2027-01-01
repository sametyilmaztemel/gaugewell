use crate::desktop::Owner;
use crate::transcript::Chunk;
use crate::Tokens;
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::path::Path;

/// One assistant message.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
pub struct Entry {
    pub id: u64,
    pub time: i64,
    counts: [i32; 4],
    pub model: u32,
    /// Index into `Ledger::emails` plus one, or zero when the record did not say.
    pub email: u32,
}

impl Entry {
    pub fn tokens(&self) -> Tokens {
        let [input, output, cache_read, cache_write] = self.counts.map(i64::from);
        Tokens { input, output, cache_read, cache_write, messages: 1 }
    }
    pub fn output(&self) -> i32 { self.counts[1] }
}

/// What was read from one record. Kept after Claude deletes it, so the history survives.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Record {
    pub offset: u64,
    pub tail: Option<u64>,
    pub session: Option<String>,
    pub email: Option<String>,
    pub entries: Vec<Entry>,
}

const VERSION: u32 = 1;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Ledger {
    pub models: Vec<String>,
    pub emails: Vec<String>,
    /// By path inside `projects/`, with "/" on every system.
    pub files: HashMap<String, Record>,
    pub owners: HashMap<String, Owner>,
}

impl Ledger {
    /// Fails rather than starting empty when the history exists but cannot be opened, so that it is never overwritten.
    pub fn load(path: &Path) -> std::io::Result<Ledger> {
        let data = match std::fs::read(path) {
            Ok(data) => data,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Ledger::default()),
            Err(error) => return Err(error),
        };
        if data.get(..4) == Some(&VERSION.to_le_bytes()[..]) {
            if let Ok(ledger) = bincode::deserialize(&data[4..]) { return Ok(ledger); }
        }
        crate::set_aside(path)?;
        Ok(Ledger::default())
    }

    pub fn save(&self, path: &Path) -> std::io::Result<()> {
        let mut data = VERSION.to_le_bytes().to_vec();
        bincode::serialize_into(&mut data, self).map_err(std::io::Error::other)?;
        crate::write_atomic(path, &data)
    }

    pub fn email(&self, index: u32) -> Option<&str> { self.emails.get((index as usize).checked_sub(1)?).map(String::as_str) }

    /// Claude writes one line per content block with the same message id, so the line with the most output wins.
    pub fn add(&mut self, chunk: Chunk, path: &str) {
        let mut record = self.files.remove(path).unwrap_or_default();
        let mut known: HashMap<u64, usize> = record.entries.iter().enumerate().map(|(i, e)| (e.id, i)).collect();
        for message in chunk.messages {
            let t = message.tokens;
            let mut entry = Entry {
                id: message.id, time: message.time, counts: [t.input as i32, t.output as i32, t.cache_read as i32, t.cache_write as i32],
                model: index(&mut self.models, &message.model), email: message.email.map_or(0, |e| index(&mut self.emails, &e) + 1),
            };
            match known.get(&message.id) {
                Some(&i) => {
                    let old = &mut record.entries[i];
                    if entry.email == 0 { entry.email = old.email; }
                    if entry.output() >= old.output() { *old = entry; } else { old.email = entry.email; }
                }
                None => { known.insert(message.id, record.entries.len()); record.entries.push(entry); }
            }
        }
        record.email = chunk.email.or(record.email);
        record.session = record.session.or(chunk.session);
        record.offset = chunk.offset;
        record.tail = chunk.tail;
        self.files.insert(path.into(), record);
    }
}

fn index(list: &mut Vec<String>, name: &str) -> u32 {
    let found = list.iter().position(|n| n == name).unwrap_or_else(|| { list.push(name.into()); list.len() - 1 });
    found as u32
}
