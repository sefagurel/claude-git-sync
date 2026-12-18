//! Reading Claude Code's transcripts (`~/.claude/projects/<folder>/<id>.jsonl`).

use serde::Serialize;
use serde_json::Value;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

/// How much of each end of a long transcript to read for its summary.
const SUMMARY_CHUNK: u64 = 256 * 1024;
/// Up to this size `summarize` reads all of a transcript.
pub const READ_WHOLE_BYTES: u64 = 2 * SUMMARY_CHUNK;
const TITLE_CHARS: usize = 80;

/// Which Claude Code front-end wrote a transcript.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Source {
    Terminal,
    Desktop,
    Sdk,
    Ide,
    #[default]
    Other,
}

impl Source {
    fn from_entrypoint(entrypoint: &str) -> Source {
        match entrypoint {
            "cli" => Source::Terminal,
            "claude-desktop" => Source::Desktop,
            e if e.starts_with("sdk") => Source::Sdk,
            e if e.contains("vscode") || e.contains("jetbrains") || e.contains("ide") => Source::Ide,
            _ => Source::Other,
        }
    }
}

/// What the two ends of a transcript say about it.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Summary {
    /// The title given to it, or its first prompt on one line.
    pub title: Option<String>,
    /// The slash command it ran, for a transcript without a prompt.
    pub command: Option<String>,
    pub cwd: Option<String>,
    pub first_ms: Option<i64>,
    pub last_ms: Option<i64>,
    pub source: Source,
    /// Has a real prompt or answer, not only a command that ran.
    pub has_conversation: bool,
    /// All of it was read. A long one is read at both ends only, so that "nothing said" means little.
    pub whole: bool,
}

/// The text blocks of a line's message.
pub fn message_texts(line: &Value) -> Vec<&str> {
    match line.get("message").and_then(|m| m.get("content")) {
        Some(Value::String(text)) => vec![text],
        Some(Value::Array(blocks)) => blocks
            .iter()
            .filter(|b| b.get("type").and_then(Value::as_str) == Some("text"))
            .filter_map(|b| b.get("text").and_then(Value::as_str))
            .collect(),
        _ => Vec::new(),
    }
}

/// A transcript's timestamp in Unix milliseconds.
pub fn parse_time(text: &str) -> Option<i64> {
    chrono::DateTime::parse_from_rfc3339(text).ok().map(|t| t.timestamp_millis())
}

fn between<'a>(text: &'a str, start: &str, end: &str) -> Option<&'a str> {
    let from = text.find(start)? + start.len();
    let to = text[from..].find(end)? + from;
    Some(&text[from..to])
}

pub fn one_line(text: &str) -> String {
    let flat = text.split_whitespace().collect::<Vec<_>>().join(" ");
    if flat.chars().count() > TITLE_CHARS {
        let mut cut: String = flat.chars().take(TITLE_CHARS - 1).collect();
        cut.push('…');
        cut
    } else {
        flat
    }
}

/// Read what a transcript says about itself, without reading all of a long one. A line cut in two
/// at the edge of a chunk does not parse and is skipped.
pub fn summarize(path: &Path) -> Option<Summary> {
    let mut file = File::open(path).ok()?;
    let size = file.metadata().ok()?.len();
    let mut text = Vec::new();
    let whole = size <= READ_WHOLE_BYTES;
    if whole {
        file.read_to_end(&mut text).ok()?;
    } else {
        file.by_ref().take(SUMMARY_CHUNK).read_to_end(&mut text).ok()?;
        text.push(b'\n');
        file.seek(SeekFrom::Start(size - SUMMARY_CHUNK)).ok()?;
        file.read_to_end(&mut text).ok()?;
    }
    let mut out = Summary { whole, ..Summary::default() };
    let (mut custom, mut generated, mut prompt, mut entrypoint) = (None, None, None, None);
    for raw in text.split(|b| *b == b'\n') {
        let Some(line) = parse_line(raw) else { continue };
        let field = |key: &str| line.get(key).and_then(Value::as_str);
        if entrypoint.is_none() {
            entrypoint = field("entrypoint").map(str::to_string);
        }
        if out.cwd.is_none() {
            out.cwd = field("cwd").map(str::to_string);
        }
        if let Some(at) = field("timestamp").and_then(parse_time) {
            out.first_ms = Some(out.first_ms.map_or(at, |t| t.min(at)));
            out.last_ms = Some(out.last_ms.map_or(at, |t| t.max(at)));
        }
        match field("type") {
            Some("custom-title") => custom = field("customTitle").filter(|t| !t.is_empty()).map(str::to_string),
            Some("ai-title") => generated = field("aiTitle").filter(|t| !t.is_empty()).map(str::to_string),
            Some("user") => {
                for text in message_texts(&line) {
                    if text.starts_with('<') {
                        if out.command.is_none() {
                            out.command = between(text, "<command-name>", "</command-name>").map(str::to_string);
                        }
                    } else {
                        out.has_conversation = true;
                        if prompt.is_none() {
                            prompt = Some(text.to_string());
                        }
                    }
                }
            }
            Some("assistant") if !message_texts(&line).is_empty() => out.has_conversation = true,
            _ => {}
        }
    }
    out.title = custom.or(generated).or_else(|| prompt.as_deref().map(one_line));
    out.source = Source::from_entrypoint(entrypoint.as_deref().unwrap_or_default());
    Some(out)
}

/// One line of a transcript. A text cut in the middle of an emoji leaves half a surrogate pair,
/// which JavaScript writes and reads but strict JSON refuses; the half becomes a replacement mark.
pub fn parse_line(raw: &[u8]) -> Option<Value> {
    if let Ok(value) = serde_json::from_slice(raw) {
        return Some(value);
    }
    serde_json::from_slice(&repair_surrogates(raw)?).ok()
}

/// `raw` with lone `\uD800`-`\uDFFF` escapes replaced, or `None` when it has none.
fn repair_surrogates(raw: &[u8]) -> Option<Vec<u8>> {
    let unit = |at: usize| -> Option<u16> {
        let digits = raw.get(at + 2..at + 6)?;
        if raw.get(at) != Some(&b'\\') || raw.get(at + 1) != Some(&b'u') {
            return None;
        }
        u16::from_str_radix(std::str::from_utf8(digits).ok()?, 16).ok()
    };
    let mut out = Vec::with_capacity(raw.len());
    let (mut i, mut changed) = (0, false);
    while i < raw.len() {
        if raw[i] != b'\\' {
            out.push(raw[i]);
            i += 1;
            continue;
        }
        match unit(i) {
            Some(0xD800..=0xDBFF) if matches!(unit(i + 6), Some(0xDC00..=0xDFFF)) => {
                out.extend_from_slice(&raw[i..i + 12]);
                i += 12;
            }
            Some(0xD800..=0xDFFF) => {
                out.extend_from_slice(b"\\ufffd");
                i += 6;
                changed = true;
            }
            _ => {
                // Any other escape, kept whole so that `\\\\ud83d` stays text.
                let end = (i + 2).min(raw.len());
                out.extend_from_slice(&raw[i..end]);
                i = end;
            }
        }
    }
    changed.then_some(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::fs;

    fn write(dir: &Path, lines: &[Value]) -> std::path::PathBuf {
        let path = dir.join("t.jsonl");
        let body: Vec<String> = lines.iter().map(Value::to_string).collect();
        fs::write(&path, body.join("\n") + "\n").unwrap();
        path
    }

    #[test]
    fn a_title_comes_from_what_was_named_then_the_first_prompt() {
        let tmp = tempfile::tempdir().unwrap();
        let prompt = |text: &str, at: &str| {
            json!({ "type": "user", "cwd": "/w", "entrypoint": "cli", "timestamp": at,
                    "message": { "role": "user", "content": text } })
        };
        let path = write(
            tmp.path(),
            &[prompt("first\n  prompt", "2026-10-01T10:00:00.000Z"), prompt("later", "2026-10-01T11:00:00.000Z")],
        );
        let s = summarize(&path).unwrap();
        assert_eq!(s.title.as_deref(), Some("first prompt"));
        assert_eq!((s.cwd.as_deref(), s.source, s.has_conversation), (Some("/w"), Source::Terminal, true));
        assert_eq!(s.last_ms.unwrap() - s.first_ms.unwrap(), 3_600_000);

        let path = write(
            tmp.path(),
            &[
                prompt("first", "2026-10-01T10:00:00.000Z"),
                json!({ "type": "ai-title", "aiTitle": "generated" }),
                json!({ "type": "custom-title", "customTitle": "chosen" }),
            ],
        );
        assert_eq!(summarize(&path).unwrap().title.as_deref(), Some("chosen"));
    }

    #[test]
    fn a_transcript_with_only_a_command_has_no_conversation() {
        let tmp = tempfile::tempdir().unwrap();
        let line = json!({ "type": "user", "entrypoint": "sdk-cli", "message": { "role": "user",
            "content": [{ "type": "text", "text": "<command-name>/doctor</command-name>" }] } });
        let s = summarize(&write(tmp.path(), &[line])).unwrap();
        assert_eq!((s.title, s.command.as_deref(), s.has_conversation), (None, Some("/doctor"), false));
        assert_eq!(s.source, Source::Sdk);
    }

    #[test]
    fn a_long_transcript_is_read_at_both_ends() {
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("t.jsonl");
        let mut body = json!({ "type": "user", "cwd": "/w", "timestamp": "2026-10-01T10:00:00Z",
            "message": { "content": "start" } })
        .to_string();
        body.push('\n');
        let filler = format!("{}\n", json!({ "type": "progress", "pad": "x".repeat(4096) }));
        for _ in 0..(SUMMARY_CHUNK as usize * 3 / filler.len()) {
            body.push_str(&filler);
        }
        body.push_str(&json!({ "type": "custom-title", "customTitle": "at the end" }).to_string());
        body.push('\n');
        fs::write(&path, body).unwrap();
        let s = summarize(&path).unwrap();
        assert_eq!((s.title.as_deref(), s.cwd.as_deref()), (Some("at the end"), Some("/w")));
    }
}
