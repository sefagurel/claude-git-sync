//! The sessions open on this Mac right now, from Claude Code's own list (`~/.claude/sessions`).
//!
//! The list is Claude Code's inner format and may change with an update, so anything it lacks is left
//! out, not guessed. The `.key` files beside the lists hold a process's secrets: they are never opened.

use crate::fsx;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::fs;
use std::path::Path;

#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", default)]
pub struct LiveSession {
    pub pid: i64,
    pub session_id: String,
    pub cwd: Option<String>,
    /// `busy` or `idle`.
    pub status: Option<String>,
    /// `interactive`, or what else started it.
    pub kind: Option<String>,
    /// `claude-desktop`, `cli`, `sdk-…`.
    pub entrypoint: Option<String>,
    pub name: Option<String>,
    pub version: Option<String>,
    /// Unix milliseconds.
    pub started_at: Option<f64>,
    pub updated_at: Option<f64>,
}

impl LiveSession {
    pub fn is_busy(&self) -> bool {
        self.status.as_deref() == Some("busy")
    }
}

fn process_is_there(pid: i64) -> bool {
    let Ok(pid) = i32::try_from(pid) else { return false };
    if pid <= 0 {
        return false;
    }
    // SAFETY: signal 0 sends nothing; it only asks whether the process exists.
    let answer = unsafe { libc::kill(pid, 0) };
    answer == 0 || std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
}

/// What is open beside this projects folder, in the order it was started.
pub fn read(projects: &Path) -> Vec<LiveSession> {
    let Some(dir) = projects.parent().map(|parent| parent.join("sessions")) else { return Vec::new() };
    let mut out = Vec::new();
    for entry in fs::read_dir(dir).into_iter().flatten().flatten() {
        let path = entry.path();
        // Only the lists, named `<pid>.json`.
        let is_list = path.extension().and_then(|ext| ext.to_str()) == Some("json")
            && path.file_stem().and_then(|stem| stem.to_str()).is_some_and(|stem| !stem.is_empty() && stem.chars().all(|c| c.is_ascii_digit()));
        if !is_list {
            continue;
        }
        let Ok(raw) = fsx::read_limited(&path, 1024 * 1024) else { continue };
        let Ok(value) = serde_json::from_slice::<Value>(&raw) else { continue };
        let text = |key: &str| value.get(key).and_then(Value::as_str).map(str::to_string);
        let number = |key: &str| value.get(key).and_then(Value::as_f64);
        let (Some(pid), Some(session_id)) = (value.get("pid").and_then(Value::as_i64), text("sessionId")) else { continue };
        if !process_is_there(pid) {
            continue;
        }
        out.push(LiveSession {
            pid,
            session_id,
            cwd: text("cwd"),
            status: text("status"),
            kind: text("kind"),
            entrypoint: text("entrypoint"),
            name: text("name"),
            version: text("version"),
            started_at: number("startedAt"),
            updated_at: number("updatedAt"),
        });
    }
    out.sort_by(|a, b| a.started_at.partial_cmp(&b.started_at).unwrap_or(std::cmp::Ordering::Equal));
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn only_lists_of_running_processes_count() {
        let tmp = tempfile::tempdir().unwrap();
        let projects = tmp.path().join("projects");
        let sessions = tmp.path().join("sessions");
        fs::create_dir_all(&sessions).unwrap();
        let me = std::process::id();
        fs::write(
            sessions.join(format!("{me}.json")),
            json!({ "pid": me, "sessionId": "s1", "status": "busy", "cwd": "/w", "kind": "interactive", "startedAt": 5 }).to_string(),
        )
        .unwrap();
        fs::write(sessions.join("999999.json"), json!({ "pid": 999_999, "sessionId": "gone" }).to_string()).unwrap();
        // Not to be opened whatever it is called.
        fs::write(sessions.join(format!("{me}.abc.key")), "secret").unwrap();
        fs::write(sessions.join("notes.json"), json!({ "pid": me, "sessionId": "other" }).to_string()).unwrap();
        let found = read(&projects);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].session_id, "s1");
        assert!(found[0].is_busy());
    }
}
