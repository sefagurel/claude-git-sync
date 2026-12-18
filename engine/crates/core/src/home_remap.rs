//! A backup taken on a Mac whose home folder was another one (another user name): its sessions ran under
//! `/Users/<old>`, here they run under this Mac's home. Without bringing the paths over, Claude opens such a session
//! in a folder that is not there: no message can be sent, and choosing the folder again archives it and starts a copy
//! (its sub-sessions stay behind with the archived one). The paths in the records and the names of the project
//! folders Claude Code keeps transcripts under are brought over to this home instead.

use crate::model::Json;
use serde_json::Value;
use std::collections::BTreeMap;
use std::path::Path;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HomeRemap {
    /// The home the backup's sessions ran under, as `/Users/<name>`.
    pub from: String,
    /// This Mac's home.
    pub to: String,
}

/// The `/Users/<name>` (or `/home/<name>`) a path is under, if any.
fn home_of(path: &str) -> Option<&str> {
    for base in ["/Users/", "/home/"] {
        if let Some(rest) = path.strip_prefix(base) {
            let name = rest.split('/').next().unwrap_or_default();
            if !name.is_empty() && name != "Shared" && !name.starts_with('.') {
                return Some(&path[..base.len() + name.len()]);
            }
        }
    }
    None
}

/// The project folder name Claude Code keeps a folder's transcripts under: every character other than an ASCII
/// letter or digit becomes `-` (`/Users/alice/Projects` → `-Users-alice-Projects`).
pub fn folder_name(path: &str) -> String {
    path.chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect()
}

impl HomeRemap {
    /// The home the sessions ran under, the commonest among their folders, when it is not `home`.
    pub fn detect<'a>(records: impl IntoIterator<Item = &'a Json>, home: &Path) -> Option<HomeRemap> {
        let mut counts: BTreeMap<String, usize> = BTreeMap::new();
        for data in records {
            for key in ["cwd", "originCwd"] {
                if let Some(found) = data.get(key).and_then(Value::as_str).and_then(home_of) {
                    *counts.entry(found.to_string()).or_default() += 1;
                }
            }
        }
        // The commonest; on a tie the first by name, so the same backup always gives the same answer.
        let from = counts.into_iter().max_by(|a, b| a.1.cmp(&b.1).then_with(|| b.0.cmp(&a.0)))?.0;
        let to = home.to_string_lossy().trim_end_matches('/').to_string();
        (!to.is_empty() && from != to).then_some(HomeRemap { from, to })
    }

    /// The path under this home, when it was under the old one (`/Users/old2` is not under `/Users/old`).
    pub fn path(&self, path: &str) -> Option<String> {
        if path == self.from {
            return Some(self.to.clone());
        }
        path.strip_prefix(&self.from).filter(|rest| rest.starts_with('/')).map(|rest| format!("{}{rest}", self.to))
    }

    /// A record with every path in it brought over: a text that is the old home or starts with it and a `/`.
    pub fn record(&self, data: &Json) -> Json {
        data.iter().map(|(key, value)| (key.clone(), self.value(value))).collect()
    }

    fn value(&self, value: &Value) -> Value {
        match value {
            Value::String(text) => Value::String(self.path(text).unwrap_or_else(|| text.clone())),
            Value::Array(items) => Value::Array(items.iter().map(|item| self.value(item)).collect()),
            Value::Object(map) => Value::Object(map.iter().map(|(key, item)| (key.clone(), self.value(item))).collect()),
            other => other.clone(),
        }
    }

    /// A project folder name under the old home, as it is under this one (others stay as they are).
    pub fn folder(&self, name: &str) -> String {
        let old = folder_name(&self.from);
        if name == old {
            return folder_name(&self.to);
        }
        match name.strip_prefix(&old) {
            Some(rest) if rest.starts_with('-') => format!("{}{rest}", folder_name(&self.to)),
            _ => name.to_string(),
        }
    }

    /// The record still names the old home as its folder: restoring it again brings it over.
    pub fn still_old(&self, data: &Json) -> bool {
        ["cwd", "originCwd", "worktreePath"]
            .iter()
            .any(|key| data.get(*key).and_then(Value::as_str).is_some_and(|path| self.path(path).is_some()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn record(value: Value) -> Json {
        value.as_object().unwrap().clone()
    }

    #[test]
    fn the_commonest_home_of_the_sessions_is_the_backups() {
        let records = [
            record(json!({ "cwd": "/Users/alice/Projects/a", "originCwd": "/Users/alice/Projects/a" })),
            record(json!({ "cwd": "/Users/alice", "originCwd": "/Volumes/Disk/x" })),
            record(json!({ "cwd": "/Users/Shared/x", "originCwd": "/Users/other/y" })),
        ];
        let found = HomeRemap::detect(records.iter(), Path::new("/Users/bob/")).unwrap();
        assert_eq!(found, HomeRemap { from: "/Users/alice".into(), to: "/Users/bob".into() });
        assert_eq!(HomeRemap::detect(records.iter(), Path::new("/Users/alice")), None);
        assert_eq!(HomeRemap::detect([record(json!({ "cwd": "/work" }))].iter(), Path::new("/Users/bob")), None);
    }

    #[test]
    fn only_paths_under_the_old_home_change() {
        let remap = HomeRemap { from: "/Users/alice".into(), to: "/Users/bob".into() };
        assert_eq!(remap.path("/Users/alice").as_deref(), Some("/Users/bob"));
        assert_eq!(remap.path("/Users/alice/Projects/x").as_deref(), Some("/Users/bob/Projects/x"));
        assert_eq!(remap.path("/Users/alice2/x"), None);
        assert_eq!(remap.path("bak /Users/alice/x"), None);
        let out = remap.record(&record(json!({
            "cwd": "/Users/alice/Projects/x",
            "folderPlace": { "cwd": "/Users/alice/Projects/x", "origin": { "realPath": "/Users/alice/Projects/x" } },
            "shellFolders": ["/Users/alice/a", "/tmp/b"],
            "title": "/Users/alice/x hakkında",
            "completedTurns": 3,
        })));
        assert_eq!(out["cwd"], "/Users/bob/Projects/x");
        assert_eq!(out["folderPlace"]["origin"]["realPath"], "/Users/bob/Projects/x");
        assert_eq!(out["shellFolders"], json!(["/Users/bob/a", "/tmp/b"]));
        assert_eq!(out["completedTurns"], 3);
        assert!(remap.still_old(&record(json!({ "cwd": "/Users/alice/Projects/x" }))));
        assert!(!remap.still_old(&out));
    }

    #[test]
    fn project_folders_under_the_old_home_take_the_new_name() {
        let remap = HomeRemap { from: "/Users/alice".into(), to: "/Users/bob".into() };
        assert_eq!(remap.folder("-Users-alice-Projects-demo"), "-Users-bob-Projects-demo");
        assert_eq!(remap.folder("-Users-alice"), "-Users-bob");
        assert_eq!(remap.folder("-Users-alice2-x"), "-Users-alice2-x");
        assert_eq!(remap.folder("-Volumes-Disk"), "-Volumes-Disk");
        assert_eq!(folder_name("/Users/alice/.claude/a_b"), "-Users-alice--claude-a-b");
    }
}
