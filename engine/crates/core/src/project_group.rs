//! Claude Projects threads copied to another account. A project lives on claude.ai, tied to one account, and cannot
//! move; in the target its threads go under a session of their own that stands for it. That session holds the
//! project's conversation as Claude's cache on this Mac had it (the app reads the cache and hands it over here),
//! with a note first saying so. Its id comes from the target and the project, so a second copy finds it again,
//! and once the user deletes it in the target it is not made again.

use crate::codex::{self, Role};
use crate::fsx;
use crate::model::*;
use anyhow::{bail, Context, Result};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

/// One project's threads in one copy.
#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Group {
    /// The project (`chan_…`).
    pub channel: String,
    /// The stand-in session's title.
    pub title: String,
    /// Its working folder: a session cannot open without one.
    pub cwd: String,
    /// The first prompt of its history: where the conversation came from.
    pub note: String,
    #[serde(default)]
    pub messages: Vec<Message>,
    /// The threads (session ids) and the name each has in the project; none keeps the session's own title.
    #[serde(default)]
    pub children: BTreeMap<String, Option<String>>,
}

#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Message {
    /// "user" or "assistant".
    pub role: String,
    pub at_ms: Option<i64>,
    pub text: String,
}

const MAX_FILE: u64 = 32 << 20;

/// The groups the app wrote to `path`, checked: a project id, a title, an absolute folder, session ids.
pub fn read(path: &Path) -> Result<Vec<Group>> {
    let groups: Vec<Group> = serde_json::from_value(fsx::read_json(path, MAX_FILE)?)?;
    for g in &groups {
        let plain = g.channel.strip_prefix("chan_").is_some_and(|rest| {
            (10..=64).contains(&rest.len()) && rest.bytes().all(|b| b.is_ascii_alphanumeric())
        });
        if !plain {
            bail!("not a project id: {}", g.channel);
        }
        if g.title.trim().is_empty() || g.title.chars().count() > 300 || g.title.contains('\n') {
            bail!("a project session needs a one-line title");
        }
        if !g.cwd.starts_with('/') {
            bail!("a project session needs an absolute folder");
        }
        if g.note.trim().is_empty() {
            bail!("a project session needs a note");
        }
        if let Some(bad) = g.children.keys().find(|c| !is_uuid(c)) {
            bail!("not a session id: {bad}");
        }
    }
    Ok(groups)
}

/// The session that stands for `channel` in the account folder `to`: the same id every time.
pub fn session_id(to: &str, channel: &str) -> String {
    codex::derived_id(&format!("ClaudeProject:{to}:{channel}"))
}

/// Its record: as Claude writes one when it adopts a terminal session, under the project's name. The permission mode
/// and model come from the target's latest session, never a free hand.
pub fn record(id: &str, group: &Group, latest: Option<&Json>, now_ms: i64) -> Json {
    let times: Vec<i64> = group.messages.iter().filter_map(|m| m.at_ms).collect();
    let mut record = json!({
        "sessionId": format!("local_{id}"),
        "cliSessionId": id,
        "cwd": group.cwd,
        "originCwd": group.cwd,
        "createdAt": times.iter().min().copied().unwrap_or(now_ms),
        "lastActivityAt": times.iter().max().copied().unwrap_or(now_ms),
        "indexedAt": now_ms,
        "isArchived": false,
        "sessionPermissionUpdates": [],
        "alwaysAllowedReasons": [],
        "adoptedFromOtherSurface": true,
        "title": group.title,
        "titleSource": "user",
    });
    let map = record.as_object_mut().expect("a JSON object");
    for key in ["permissionMode", "model"] {
        if let Some(value) = latest.and_then(|d| d.get(key)) {
            let bypass = key == "permissionMode" && value.as_str() == Some("bypassPermissions");
            map.insert(key.into(), if bypass { json!("acceptEdits") } else { value.clone() });
        }
    }
    map.clone()
}

/// Where its transcript goes.
pub fn transcript_path(projects: &Path, id: &str, group: &Group) -> PathBuf {
    projects.join(codex::project_folder(&group.cwd)).join(format!("{id}.jsonl"))
}

/// Writes its transcript unless one is there already (then nothing changes). True if written.
pub fn write_transcript(projects: &Path, id: &str, group: &Group) -> Result<bool> {
    let path = transcript_path(projects, id, group);
    if fs::symlink_metadata(&path).is_ok() {
        return Ok(false);
    }
    let mut rows: Vec<(String, Role, Option<i64>, String)> = Vec::new();
    for (n, m) in group.messages.iter().enumerate() {
        let text = m.text.trim();
        if text.is_empty() {
            continue;
        }
        let role = if m.role == "user" { Role::User } else { Role::Assistant };
        match rows.last_mut() {
            Some(last) if last.1 == role => {
                last.3.push_str("\n\n");
                last.3.push_str(text);
            }
            _ => rows.push((format!("m{n}"), role, m.at_ms, text.to_string())),
        }
    }
    // The history has to start with a prompt, and says where it came from.
    match rows.first_mut() {
        Some(first) if first.1 == Role::User => first.3 = format!("{}\n\n{}", group.note.trim(), first.3),
        _ => {
            let at = rows.first().and_then(|r| r.2);
            rows.insert(0, ("note".into(), Role::User, at, group.note.trim().to_string()));
        }
    }
    fsx::create_private_dir_all(path.parent().context("no folder")?)?;
    let mut lines = codex::lines_from("claude-project", id, &group.cwd, None, &rows);
    lines.push(json!({ "type": "custom-title", "customTitle": group.title, "sessionId": id }).to_string());
    let body = lines.join("\n") + "\n";
    if !fsx::atomic_write(&path, body.as_bytes(), None, true)? {
        return Ok(false);
    }
    // Every line has to read back.
    let back = fs::read_to_string(&path)?;
    let said = back
        .lines()
        .filter_map(|l| serde_json::from_str::<Value>(l).ok())
        .filter(|v| matches!(v.get("type").and_then(Value::as_str), Some("user" | "assistant")))
        .count();
    if said != rows.len() {
        fs::remove_file(&path)?;
        bail!("what was written to {} does not read back", path.display());
    }
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn group() -> Group {
        Group {
            channel: "chan_01AAAAAAAAAAAAAAAAAAAAAA".into(),
            title: "[project] Deneme".into(),
            cwd: "/work".into(),
            note: "[Not]".into(),
            messages: vec![
                Message { role: "assistant".into(), at_ms: Some(1_000), text: "Merhaba".into() },
                Message { role: "user".into(), at_ms: Some(2_000), text: "Soru".into() },
                Message { role: "assistant".into(), at_ms: Some(3_000), text: "Yanıt".into() },
                Message { role: "assistant".into(), at_ms: Some(4_000), text: "Ek".into() },
            ],
            children: BTreeMap::new(),
        }
    }

    #[test]
    fn the_same_project_in_the_same_account_is_the_same_session() {
        let a = session_id("acct/org", "chan_01AAAAAAAAAAAAAAAAAAAAAA");
        assert_eq!(a, session_id("acct/org", "chan_01AAAAAAAAAAAAAAAAAAAAAA"));
        assert_ne!(a, session_id("other/org", "chan_01AAAAAAAAAAAAAAAAAAAAAA"));
        assert!(is_uuid(&a));
    }

    #[test]
    fn its_history_starts_with_the_note_and_is_written_once() {
        let tmp = tempfile::tempdir().unwrap();
        let id = session_id("acct/org", "chan_01AAAAAAAAAAAAAAAAAAAAAA");
        assert!(write_transcript(tmp.path(), &id, &group()).unwrap());
        let path = transcript_path(tmp.path(), &id, &group());
        let lines: Vec<Value> =
            fs::read_to_string(&path).unwrap().lines().map(|l| serde_json::from_str(l).unwrap()).collect();
        let kinds: Vec<&str> = lines.iter().filter_map(|l| l["type"].as_str()).collect();
        // The note before the greeting, the two answers in a row as one.
        assert_eq!(kinds, ["user", "assistant", "user", "assistant", "custom-title"]);
        assert_eq!(lines[0]["message"]["content"], "[Not]");
        assert_eq!(lines[3]["message"]["content"][0]["text"], "Yanıt\n\nEk");
        assert_eq!(lines[1]["parentUuid"], lines[0]["uuid"]);
        assert_eq!(lines[4]["customTitle"], "[project] Deneme");
        let before = fs::read(&path).unwrap();
        assert!(!write_transcript(tmp.path(), &id, &group()).unwrap(), "a second time changes nothing");
        assert_eq!(fs::read(&path).unwrap(), before);
    }

    #[test]
    fn its_record_never_gets_a_free_hand() {
        let latest = json!({ "permissionMode": "bypassPermissions", "model": "claude-opus-5-5" });
        let r = record("x", &group(), latest.as_object(), 9_000);
        assert_eq!((&r["permissionMode"], &r["model"]), (&json!("acceptEdits"), &json!("claude-opus-5-5")));
        assert_eq!((&r["createdAt"], &r["lastActivityAt"], &r["title"]), (&json!(1_000), &json!(4_000), &json!("[project] Deneme")));
    }
}
