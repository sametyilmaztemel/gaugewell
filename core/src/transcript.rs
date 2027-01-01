use crate::{fnv1a, Tokens};
use memchr::memmem;
use serde::Deserialize;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

pub struct Message { pub id: u64, pub time: i64, pub tokens: Tokens, pub model: String, pub email: Option<String> }

#[derive(Default)]
pub struct Chunk {
    pub messages: Vec<Message>,
    pub session: Option<String>,
    /// Just after the last complete line. An unfinished last line is read again next time.
    pub offset: u64,
    /// Hash of the bytes before `offset`. A mismatch means that the record was rewritten.
    pub tail: Option<u64>,
    /// The account signed in at the end of the chunk.
    pub email: Option<String>,
}

#[derive(Deserialize)]
struct Line {
    #[serde(rename = "type")]
    kind: Option<String>,
    uuid: Option<String>,
    timestamp: Option<String>,
    message: Option<Body>,
}
#[derive(Deserialize)]
struct Body { id: Option<String>, model: Option<String>, usage: Option<Usage> }
#[derive(Deserialize)]
struct Usage {
    input_tokens: Option<f64>,
    output_tokens: Option<f64>,
    cache_read_input_tokens: Option<f64>,
    cache_creation_input_tokens: Option<f64>,
}

/// Starts at `from` when the bytes before it still match `tail`, otherwise reads the whole file again.
pub fn parse(path: &Path, from: u64, tail: Option<u64>, email: Option<String>) -> std::io::Result<Chunk> {
    let mut file = File::open(path)?;
    let start = if tail.is_some() && hash_before(&mut file, from)? == tail { from } else { 0 };
    file.seek(SeekFrom::Start(start))?;
    let mut chunk = Chunk { offset: start, email: if start == 0 { None } else { email }, ..Chunk::default() };
    let (mut carry, mut block) = (Vec::new(), vec![0u8; 4 << 20]);
    loop {
        let count = match file.read(&mut block) {
            Ok(0) => break,
            Ok(count) => count,
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(error) => return Err(error),
        };
        carry.extend_from_slice(&block[..count]);
        // Only the new part can hold the last line break.
        let Some(last) = memchr::memrchr(b'\n', &carry[carry.len() - count..]).map(|i| i + carry.len() - count) else { continue };
        for line in carry[..last].split(|byte| *byte == b'\n') { read_line(line, &mut chunk); }
        chunk.offset += last as u64 + 1;
        carry.drain(..=last);
    }
    chunk.tail = hash_before(&mut file, chunk.offset)?;
    Ok(chunk)
}

fn hash_before(file: &mut File, offset: u64) -> std::io::Result<Option<u64>> {
    let length = offset.min(256);
    if length == 0 || file.metadata()?.len() < offset { return Ok(None); }
    file.seek(SeekFrom::Start(offset - length))?;
    let mut bytes = vec![0u8; length as usize];
    file.read_exact(&mut bytes)?;
    Ok(Some(fnv1a(&bytes)))
}

fn read_line(line: &[u8], chunk: &mut Chunk) {
    let has = |needle: &str| memmem::find(line, needle.as_bytes()).is_some();
    if chunk.session.is_none() && has("\"sessionId\"") {
        chunk.session = serde_json::from_slice::<serde_json::Value>(line).ok().and_then(|v| Some(v.get("sessionId")?.as_str()?.to_owned()));
    }
    // Claude Code writes `userEmail` into each session's context, and again when the account changes.
    if has("\"userEmail\"") {
        if let Ok(value) = serde_json::from_slice::<serde_json::Value>(line) {
            if value["type"] == "attachment" && value["attachment"]["type"] == "session_context" {
                if let Some(email) = value["attachment"]["context"]["userEmail"].as_str().and_then(address) { chunk.email = Some(email); }
            }
        }
    }
    if has("\"usage\"") && has("\"assistant\"") {
        if let Some(mut message) = message(line) { message.email = chunk.email.clone(); chunk.messages.push(message); }
    }
}

fn message(line: &[u8]) -> Option<Message> {
    let line: Line = serde_json::from_slice(line).ok()?;
    if line.kind.as_deref() != Some("assistant") { return None; }
    let body = line.message?;
    let usage = body.usage?;
    let id = body.id.or(line.uuid)?;
    let time = chrono::DateTime::parse_from_rfc3339(&line.timestamp?).ok()?.timestamp();
    let model = body.model.unwrap_or_else(|| "?".into());
    if model == "<synthetic>" { return None; }
    let count = |value: Option<f64>| value.unwrap_or(0.0).clamp(0.0, f64::from(i32::MAX)) as i64;
    Some(Message {
        id: fnv1a(id.as_bytes()), time, model, email: None,
        tokens: Tokens {
            input: count(usage.input_tokens), output: count(usage.output_tokens),
            cache_read: count(usage.cache_read_input_tokens), cache_write: count(usage.cache_creation_input_tokens), messages: 1,
        },
    })
}

/// The first email address in a text.
pub fn address(text: &str) -> Option<String> {
    text.split_whitespace().map(|word| word.trim_matches(|c| ".,;:<>()\"'".contains(c))).find(|word| {
        let parts: Vec<&str> = word.split('@').collect();
        parts.len() == 2 && !parts[0].is_empty() && parts[1].contains('.')
    }).map(str::to_lowercase)
}
