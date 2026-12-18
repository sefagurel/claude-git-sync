//! Sessions started in the terminal: transcripts no account's index knows, who the terminal is
//! signed in to, and listing a transcript in an account the way Claude adopts a terminal session.

use crate::apply::{self, Lock};
use crate::ctx::Ctx;
use crate::model::*;
use crate::sessions::find_partition;
use crate::transcript::{self, Source, Summary};
use crate::{fsx, scan};
use anyhow::Result;
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, SystemTime};

/// Who the terminal's Claude Code is signed in to (`~/.claude.json`).
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Login {
    pub account: String,
    pub org: Option<String>,
    pub email: Option<String>,
}

pub fn login(ctx: &Ctx) -> Option<Login> {
    let root = fsx::read_json(&ctx.paths.claude_json, 64 * 1024 * 1024).ok()?;
    let oauth = root.get("oauthAccount")?;
    let text = |key: &str| oauth.get(key).and_then(Value::as_str).map(str::to_string);
    Some(Login { account: text("accountUuid")?, org: text("organizationUuid"), email: text("emailAddress") })
}

/// A transcript no account's index knows.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TerminalSession {
    /// The transcript's id; it becomes the session's `cliSessionId`.
    pub id: String,
    pub path: PathBuf,
    pub title: Option<String>,
    pub command: Option<String>,
    pub cwd: Option<String>,
    pub first_ms: Option<i64>,
    pub last_ms: Option<i64>,
    pub size: u64,
    pub source: Source,
    pub has_conversation: bool,
    /// Some account has it marked as deleted.
    pub deleted_somewhere: bool,
}

/// Transcripts under `root`: `<folder>/<id>.jsonl`, regular files with a UUID for a name, or links to one's own moved
/// transcript (`fsx::own_link_target`), by where the file really is.
pub(crate) fn transcripts_in(root: &Path, home: &Path) -> Vec<(String, PathBuf, u64, i128)> {
    let mut out = Vec::new();
    let Ok(folders) = fs::read_dir(root) else { return out };
    for folder in folders.flatten() {
        if fsx::is_symlink(&folder.path()) {
            continue;
        }
        let Ok(files) = fs::read_dir(folder.path()) else { continue };
        for file in files.flatten() {
            let name = file.file_name().to_string_lossy().into_owned();
            let Some(id) = name.strip_suffix(".jsonl").filter(|id| is_uuid(id)) else { continue };
            let Ok(md) = fs::symlink_metadata(file.path()) else { continue };
            if md.is_file() {
                out.push((id.to_string(), file.path(), md.len(), fsx::mtime_ns(&md)));
            } else if let Some(real) = fsx::own_link_target(&file.path(), false, home) {
                // Moved into a project and linked back: read where it really is.
                let Ok(md) = fs::symlink_metadata(&real) else { continue };
                out.push((id.to_string(), real, md.len(), fsx::mtime_ns(&md)));
            }
        }
    }
    out
}

/// Transcripts no account's index refers to, newest first.
pub fn scan(ctx: &Ctx) -> Vec<TerminalSession> {
    let mut claimed: HashSet<String> = HashSet::new();
    let mut marked: HashSet<String> = HashSet::new();
    for part in scan::discover(ctx, Surface::Code) {
        let state = scan::scan_partition(ctx, &part);
        for (uuid, record) in &state.records {
            claimed.insert(uuid.clone());
            if let Some(data) = &record.data {
                claimed.extend(transcript_ids(data));
            }
        }
        marked.extend(state.tombs.into_keys());
    }
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for root in &ctx.paths.projects {
        for (id, path, size, mtime_ns) in transcripts_in(root, &ctx.paths.home) {
            if claimed.contains(&id) || !seen.insert(id.clone()) {
                continue;
            }
            let Some(Summary { title, command, cwd, first_ms, last_ms, source, has_conversation, .. }) =
                transcript::summarize(&path)
            else {
                continue;
            };
            let mtime_ms = mtime_ns.div_euclid(1_000_000) as i64;
            let deleted_somewhere = marked.contains(&id);
            out.push(TerminalSession {
                id,
                path,
                title,
                command,
                cwd,
                first_ms: first_ms.or(Some(mtime_ms)),
                last_ms: last_ms.or(Some(mtime_ms)),
                size,
                source,
                has_conversation,
                deleted_somewhere,
            });
        }
    }
    out.sort_by_key(|s| std::cmp::Reverse(s.last_ms));
    out
}

// ------------------------------------------------------------------------ into an account

/// Why a chosen transcript was not listed in the account.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum NotAdded {
    /// No such transcript on this Mac.
    NotFound,
    /// The account lists it already.
    AlreadyThere,
    /// Its working folder is not known, and a session cannot open without one.
    NoFolder,
}

/// What listing transcripts in an account did.
#[derive(Clone, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Adopted {
    pub added: Vec<String>,
    pub not_added: BTreeMap<String, NotAdded>,
    pub errors: Vec<String>,
}

/// The record Claude writes when it adopts a terminal session. It gives the user's default
/// permission mode and model; here they come from the target's latest session.
fn adopted_record(id: &str, summary: &Summary, cwd: &str, latest: Option<&Json>, now_ms: i64) -> Json {
    let mut record = json!({
        "sessionId": format!("local_{id}"),
        "cliSessionId": id,
        "cwd": cwd,
        "originCwd": cwd,
        "createdAt": summary.first_ms.unwrap_or(now_ms),
        "lastActivityAt": summary.last_ms.unwrap_or(now_ms),
        "indexedAt": now_ms,
        "isArchived": false,
        "sessionPermissionUpdates": [],
        "alwaysAllowedReasons": [],
        "adoptedFromOtherSurface": true,
    });
    let map = record.as_object_mut().expect("a JSON object");
    if let Some(title) = summary.title.as_ref().or(summary.command.as_ref()) {
        map.insert("title".into(), json!(title));
        map.insert("titleSource".into(), json!("auto"));
    }
    for key in ["permissionMode", "model"] {
        if let Some(value) = latest.and_then(|d| d.get(key)) {
            // Claude never gives a session it adopts a free hand, whatever the last one had.
            let bypass = key == "permissionMode" && value.as_str() == Some("bypassPermissions");
            map.insert(key.into(), if bypass { json!("acceptEdits") } else { value.clone() });
        }
    }
    map.clone()
}

/// List these transcripts in the account folder `to`, the way Claude adopts a terminal session.
/// Claude shows them once it next loads that account's list; nothing already there changes.
pub fn adopt(ctx: &Ctx, to: &str, ids: &[String]) -> Result<Adopted> {
    let _lock = Lock::acquire(ctx, Duration::from_secs(30))?;
    let part = find_partition(ctx, to)?;
    let target = scan::scan_partition(ctx, &part);
    let listed: HashSet<String> = target
        .records
        .iter()
        .flat_map(|(uuid, record)| {
            let mut ids = record.data.as_deref().map(transcript_ids).unwrap_or_default();
            ids.insert(uuid.clone());
            ids
        })
        .collect();
    let latest = target
        .records
        .values()
        .filter_map(|r| r.data.as_deref())
        .max_by_key(|d| d.get("lastActivityAt").and_then(Value::as_i64).unwrap_or(0));
    let mut on_disk: BTreeMap<String, PathBuf> = BTreeMap::new();
    for root in &ctx.paths.projects {
        for (id, path, _, _) in transcripts_in(root, &ctx.paths.home) {
            on_disk.entry(id).or_insert(path);
        }
    }
    let now_ms = (fsx::now_secs() * 1000.0) as i64;
    let mut out = Adopted::default();
    let mut actions = Vec::new();
    for id in ids {
        if listed.contains(id) {
            out.not_added.insert(id.clone(), NotAdded::AlreadyThere);
            continue;
        }
        let Some(summary) = on_disk.get(id).and_then(|path| transcript::summarize(path)) else {
            out.not_added.insert(id.clone(), NotAdded::NotFound);
            continue;
        };
        let Some(cwd) = summary.cwd.clone() else {
            out.not_added.insert(id.clone(), NotAdded::NoFolder);
            continue;
        };
        let mut write = Action::new(ActionKind::WriteRecord, &part, format!("local_{id}.json"));
        write.additive = true;
        write.extra = ActionExtra::Record {
            portable: Arc::new(adopted_record(id, &summary, &cwd, latest, now_ms)),
            expect_mtime_ns: None,
            source_state: false,
        };
        actions.push(write);
        // As a copy does: a deletion mark the account keeps for it would make it go again. The mark
        // goes to the trash; with the account loaded in Claude it stays, and the record, written
        // now, is newer than it.
        if target.tombs.contains_key(id) {
            actions.push(Action::new(ActionKind::TrashTomb, &part, format!("deleted_{id}")));
        }
    }
    if actions.is_empty() {
        return Ok(out);
    }
    let outcome = apply::apply_manual(ctx, &actions, "import")?;
    for id in crate::sessions::written_sessions(&outcome) {
        // As Claude does when it adopts one: Claude Code's cleanup of old transcripts must not
        // take it right away.
        if let Some(path) = on_disk.get(&id) {
            if let Ok(f) = fs::OpenOptions::new().write(true).open(path) {
                let _ = f.set_modified(SystemTime::now());
            }
        }
        out.added.push(id);
    }
    out.errors = outcome.errors;
    Ok(out)
}
