//! Taking sessions out of a backup: what a backup holds and how each session stands here, and
//! putting one back in an account. The app unpacks its zip backups into this layout:
//! `app-support/claude-code-sessions/<account>/<org>/local_<id>.json` and
//! `dot-claude/projects/<folder>/<id>.jsonl`, with `file-history/<id>` beside them.

use crate::apply::{self, Lock};
use crate::config::State;
use crate::ctx::Ctx;
use crate::desktop;
use crate::fsx;
use crate::home_remap::HomeRemap;
use crate::lang::mask_secrets;
use crate::live;
use crate::model::*;
use crate::paths::Paths;
use crate::scan;
use crate::sessions::{find_partition, status_of, CopyStatus};
use crate::snapshot;
use crate::terminal;
use anyhow::{bail, Context, Result};
use serde::Serialize;
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::fs::{self, File};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, SystemTime};

/// The home the sessions on this Mac run under: HOME, unless `CC_SAME_PATHS_HOME` says otherwise (trials that run
/// on a clone of real data with HOME pointing elsewhere).
fn sessions_home(ctx: &Ctx) -> PathBuf {
    std::env::var_os("CC_SAME_PATHS_HOME").filter(|v| !v.is_empty()).map(PathBuf::from).unwrap_or_else(|| ctx.paths.home.clone())
}

/// Where backups keep transcripts.
fn backup_projects(backup: &Path) -> PathBuf {
    backup.join("dot-claude").join("projects")
}

/// The transcripts on this Mac, by id (sub-agents' and other files left out).
fn transcripts_here(paths: &Paths) -> BTreeMap<String, PathBuf> {
    let mut out = BTreeMap::new();
    for root in &paths.projects {
        for (id, path, _, _) in terminal::transcripts_in(root, &paths.home) {
            out.entry(id).or_insert(path);
        }
    }
    out
}

fn claude_home(paths: &Paths) -> Option<PathBuf> {
    paths.projects.first().and_then(|root| root.parent().map(Path::to_path_buf))
}

fn records_root(backup: &Path) -> Option<PathBuf> {
    [backup.join("app-support").join("claude-code-sessions"), backup.join("claude-code-sessions")]
        .into_iter()
        .find(|path| path.is_dir())
}

fn account_folders(root: &Path) -> Vec<(String, PathBuf)> {
    let mut out = Vec::new();
    for acct in fs::read_dir(root).into_iter().flatten().flatten() {
        let acct_name = acct.file_name().to_string_lossy().into_owned();
        if !is_uuid(&acct_name) {
            continue;
        }
        for org in fs::read_dir(acct.path()).into_iter().flatten().flatten() {
            let org_name = org.file_name().to_string_lossy().into_owned();
            if is_uuid(&org_name) && org.path().is_dir() {
                out.push((format!("{acct_name}/{org_name}"), org.path()));
            }
        }
    }
    out.sort();
    out
}

/// How a session in a backup stands here.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum HereState {
    /// Listed, and its transcript is there.
    Here,
    /// Listed, but its transcript is not.
    NoTranscript,
    /// Its transcript is there, but no list has it.
    NotListed,
    /// Nothing of it.
    Missing,
}

#[derive(Clone, Debug, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BackupSession {
    pub id: String,
    pub title: Option<String>,
    pub cwd: Option<String>,
    pub last_ms: Option<i64>,
    pub archived: bool,
    pub account: String,
    pub in_backup: bool,
    pub here: HereState,
}

/// The session records in a backup, whichever accounts they are in.
struct BackedUp {
    key: String,
    uuid: String,
    data: Json,
    mtime_ns: i128,
}

fn backed_up_records(backup: &Path) -> Vec<BackedUp> {
    let Some(root) = records_root(backup) else { return Vec::new() };
    let mut newest: BTreeMap<String, BackedUp> = BTreeMap::new();
    for (key, folder) in account_folders(&root) {
        for entry in fs::read_dir(&folder).into_iter().flatten().flatten() {
            let name = entry.file_name().to_string_lossy().into_owned();
            let Some(uuid) = name.strip_prefix("local_").and_then(|n| n.strip_suffix(".json")).filter(|u| is_uuid(u))
            else {
                continue;
            };
            let Ok(Value::Object(data)) = fsx::read_json(&entry.path(), MAX_RECORD_BYTES) else { continue };
            let mtime_ns = entry.metadata().map(|md| fsx::mtime_ns(&md)).unwrap_or(0);
            if newest.get(uuid).is_none_or(|known| known.mtime_ns < mtime_ns) {
                newest.insert(uuid.to_string(), BackedUp { key: key.clone(), uuid: uuid.to_string(), data, mtime_ns });
            }
        }
    }
    newest.into_values().collect()
}

fn backup_folder(root: &Path, id: &str) -> Result<PathBuf> {
    if id.is_empty() || id.contains('/') || id.starts_with('.') {
        bail!("no such backup: {id}");
    }
    let path = root.join(id);
    if !path.is_dir() {
        bail!("no such backup: {id}");
    }
    Ok(path)
}

fn in_backup(backup: &Path, id: &str) -> Option<PathBuf> {
    let name = format!("{id}.jsonl");
    fs::read_dir(backup_projects(backup))
        .into_iter()
        .flatten()
        .flatten()
        .map(|folder| folder.path().join(&name))
        .find(|path| path.is_file())
}

fn listed_here(ctx: &Ctx) -> HashSet<String> {
    let mut out = HashSet::new();
    for part in scan::discover(ctx, Surface::Code) {
        if !part.is_hub() {
            out.extend(scan::scan_partition(ctx, &part).records.into_keys());
        }
    }
    out
}

/// What is in one backup, newest first, and how each stands here.
pub fn backup_sessions(ctx: &Ctx, root: &Path, id: &str) -> Result<Vec<BackupSession>> {
    let backup = backup_folder(root, id)?;
    let here = transcripts_here(&ctx.paths);
    let on_disk: HashSet<&str> = here.keys().map(String::as_str).collect();
    let listed = listed_here(ctx);
    let mut out = Vec::new();
    for record in backed_up_records(&backup) {
        let text = |key: &str| {
            record.data.get(key).and_then(Value::as_str).filter(|text| !text.is_empty()).map(str::to_string)
        };
        // An id names a file: one that is not an id would reach outside the backup.
        let link = text("cliSessionId").filter(|id| is_marker_id(id));
        if record.data.get("prewarmHidden").and_then(Value::as_bool) == Some(true) {
            continue;
        }
        let transcript_here = link.as_deref().is_some_and(|id| on_disk.contains(id));
        let state = match (listed.contains(&record.uuid), transcript_here) {
            (true, true) => HereState::Here,
            (true, false) => HereState::NoTranscript,
            (false, true) => HereState::NotListed,
            (false, false) => HereState::Missing,
        };
        out.push(BackupSession {
            id: record.uuid.clone(),
            title: text("title").map(|title| mask_secrets(&title).0),
            cwd: text("cwd"),
            last_ms: record.data.get("lastActivityAt").and_then(Value::as_i64),
            archived: record.data.get("isArchived").and_then(Value::as_bool) == Some(true),
            account: record.key.clone(),
            in_backup: link.as_deref().is_some_and(|id| in_backup(&backup, id).is_some()),
            here: state,
        });
    }
    out.sort_by(|a, b| b.last_ms.cmp(&a.last_ms).then_with(|| a.id.cmp(&b.id)));
    Ok(out)
}

#[derive(Clone, Debug, Default, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PlannedTranscript {
    pub id: String,
    pub main: bool,
    pub in_backup: bool,
    /// It stays as it is: nothing is written over, unless the backup's grows it (`grows`).
    pub exists_here: bool,
    /// The backup's is the one here with more after it: with --update it takes its place.
    pub grows: bool,
    /// The project folder it goes in (the backup's; from another home, brought over to this one).
    pub folder: Option<String>,
    /// Here, but in another project folder (the old home's): a copy goes where Claude Code looks for it.
    pub elsewhere: bool,
}

#[derive(Clone, Debug, Default, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BackupRestorePlan {
    pub session: String,
    pub title: Option<String>,
    pub cwd: Option<String>,
    pub to: String,
    /// The list gets its record.
    pub writes_record: bool,
    /// The record here is brought to the backup's (with --update): its account's own fields and archive state stay.
    pub updates_record: bool,
    pub record_exists: bool,
    /// How the backup's copy stands against the one here.
    pub status: Option<CopyStatus>,
    /// Transcripts here the backup's grow (with --update).
    pub extends: u64,
    pub transcripts: Vec<PlannedTranscript>,
    pub copies: u64,
    /// Deletion marks that would make the session go again.
    pub markers: u64,
    pub claude_open: bool,
    /// The backup's sessions ran under another home: their paths come over to this Mac's (`homeFrom` → `homeTo`).
    pub home_from: Option<String>,
    pub home_to: Option<String>,
    /// Archived here, not in the backup, and asked to (`--unarchive`): it comes out of the archive.
    pub unarchives: bool,
    /// `nothing`, `open`, `notInBackup`, or none. Closing Claude is the app's part.
    pub blocked: Option<String>,
}

/// A backed-up record as the scan gives one, for comparing as a copy between accounts does.
fn as_record(b: &BackedUp) -> Record {
    Record {
        uuid: b.uuid.clone(),
        path: PathBuf::new(),
        mtime_ns: b.mtime_ns,
        size: 0,
        nlink: 1,
        data: Some(Arc::new(b.data.clone())),
        error: None,
    }
}

/// How each session in a backup stands against the account folder `to`, as a copy between accounts sees it:
/// missing there, older there (the backup's copy is further on), newer there (or gone on both ways), the same.
pub fn compare(ctx: &Ctx, root: &Path, id: &str, to: &str) -> Result<BTreeMap<String, CopyStatus>> {
    let backup = backup_folder(root, id)?;
    let target = scan::scan_partition(ctx, &find_partition(ctx, to)?);
    let records = backed_up_records(&backup);
    let remap = HomeRemap::detect(records.iter().map(|b| &b.data), &sessions_home(ctx));
    Ok(records.iter().map(|b| (b.uuid.clone(), status_here(b, target.records.get(&b.uuid), remap.as_ref()))).collect())
}

/// As a copy between accounts sees it; and a copy here that still names the old home's folder (restored before
/// paths were brought over) is behind the backup's: restoring it again brings it over.
fn status_here(b: &BackedUp, here: Option<&Record>, remap: Option<&HomeRemap>) -> CopyStatus {
    let status = status_of(&as_record(b), here);
    let still_old = remap.is_some_and(|m| here.and_then(|r| r.data.as_deref()).is_some_and(|d| m.still_old(d)));
    if matches!(status, CopyStatus::Same) && still_old {
        CopyStatus::OlderInTarget
    } else {
        status
    }
}

/// Where a transcript is in the backup, where it goes here, and whether it is there already.
struct Located {
    source: Option<PathBuf>,
    /// The one here that counts: from another home, only the one where Claude Code looks for it.
    current: Option<PathBuf>,
    /// From another home: the one here in the old home's project folder, when there is none where it should be.
    elsewhere: Option<PathBuf>,
    folder: Option<String>,
}

fn locate(ctx: &Ctx, backup: &Path, here: &BTreeMap<String, PathBuf>, id: &str, remap: Option<&HomeRemap>) -> Located {
    let source = in_backup(backup, id);
    let found = here.get(id).cloned();
    let folder_of = |path: &Path| path.parent().and_then(Path::file_name).map(|name| name.to_string_lossy().into_owned());
    let Some(remap) = remap else {
        let folder = source.as_deref().and_then(folder_of);
        return Located { source, current: found, elsewhere: None, folder };
    };
    let folder = source.as_deref().or(found.as_deref()).and_then(folder_of).map(|name| remap.folder(&name));
    let expected = folder
        .as_ref()
        .zip(ctx.paths.projects.first())
        .map(|(name, root)| root.join(name).join(format!("{id}.jsonl")));
    let current = expected.filter(|path| path.is_file());
    let elsewhere = if current.is_none() { found } else { None };
    Located { source, current, elsewhere, folder }
}

/// Whether `longer` is `shorter` with more after it: then putting it in place loses nothing.
fn grows(shorter: &Path, longer: &Path) -> Result<bool> {
    let (a, b) = (fs::metadata(shorter)?.len(), fs::metadata(longer)?.len());
    if a >= b {
        return Ok(false);
    }
    let (mut x, mut y) = (File::open(shorter)?, File::open(longer)?.take(a));
    let (mut bx, mut by) = (vec![0u8; 1 << 20], vec![0u8; 1 << 20]);
    loop {
        let n = x.read(&mut bx)?;
        if n == 0 {
            return Ok(true);
        }
        y.read_exact(&mut by[..n])?;
        if bx[..n] != by[..n] {
            return Ok(false);
        }
    }
}

/// `longer` in place of `target` (a transcript it grows): a copy beside it, then a rename over it.
fn grow_into(longer: &Path, target: &Path) -> Result<()> {
    let name = target.file_name().context("no file name")?.to_string_lossy().into_owned();
    let temporary = target.with_file_name(format!("{}{}-{name}", fsx::TMP_PREFIX, std::process::id()));
    let _ = fs::remove_file(&temporary);
    fsx::clone_file(longer, &temporary)?;
    fs::rename(&temporary, target).with_context(|| format!("could not update {}", target.display()))
}

/// What taking a session out of a backup would do. Reads only. With `update`, a session already here is brought
/// to the backup's: its record, and its transcripts where the backup's only add to them.
pub fn restore_plan(
    ctx: &Ctx,
    root: &Path,
    id: &str,
    session: &str,
    to: &str,
    update: bool,
    unarchive: bool,
) -> Result<BackupRestorePlan> {
    let backup = backup_folder(root, id)?;
    let target = find_partition(ctx, to)?;
    let records = backed_up_records(&backup);
    let remap = HomeRemap::detect(records.iter().map(|b| &b.data), &sessions_home(ctx));
    let Some(record) = records.into_iter().find(|r| r.uuid == session) else {
        bail!("this backup has no such session: {session}")
    };
    let text = |key: &str| record.data.get(key).and_then(Value::as_str).map(str::to_string);
    let state = scan::scan_partition(ctx, &target);
    let mut plan = BackupRestorePlan {
        session: session.to_string(),
        title: text("title").map(|title| mask_secrets(&title).0),
        cwd: text("cwd"),
        to: to.to_string(),
        record_exists: state.records.contains_key(session),
        claude_open: desktop::is_running(ctx),
        home_from: remap.as_ref().map(|m| m.from.clone()),
        home_to: remap.as_ref().map(|m| m.to.clone()),
        ..BackupRestorePlan::default()
    };
    plan.writes_record = !plan.record_exists;
    let here_record = state.records.get(session);
    let status = status_here(&record, here_record, remap.as_ref());
    plan.status = Some(status);
    let archived = |data: Option<&Json>| data.and_then(|d| d.get("isArchived")).and_then(Value::as_bool) == Some(true);
    plan.unarchives = update
        && unarchive
        && archived(here_record.and_then(|r| r.data.as_deref()))
        && !archived(Some(&record.data));
    plan.updates_record = update
        && plan.record_exists
        && (!matches!(status, CopyStatus::Same | CopyStatus::UnreadableInTarget) || plan.unarchives);
    let here = transcripts_here(&ctx.paths);
    let main = text("cliSessionId").unwrap_or_default();
    let mut ids: Vec<String> = transcript_ids(&record.data).into_iter().collect();
    ids.sort_by_key(|id| *id != main);
    for transcript in ids {
        let at = locate(ctx, &backup, &here, &transcript, remap.as_ref());
        let grown = match (update, &at.source, &at.current) {
            (true, Some(source), Some(current)) => grows(current, source).unwrap_or(false),
            _ => false,
        };
        let planned = PlannedTranscript {
            main: transcript == main,
            in_backup: at.source.is_some(),
            exists_here: at.current.is_some(),
            grows: grown,
            folder: at.folder,
            elsewhere: at.elsewhere.is_some(),
            id: transcript,
        };
        if (planned.in_backup || planned.elsewhere) && !planned.exists_here {
            plan.copies += 1;
        }
        if planned.grows {
            plan.extends += 1;
        }
        plan.transcripts.push(planned);
    }
    let mut marks: BTreeSet<&str> = plan.transcripts.iter().map(|t| t.id.as_str()).collect();
    marks.insert(session);
    plan.markers = marks.iter().filter(|id| state.tombs.contains_key(**id)).count() as u64;
    let open: HashSet<String> =
        ctx.paths.projects.iter().flat_map(|root| live::read(root)).map(|s| s.session_id).collect();
    plan.blocked = if plan.transcripts.iter().any(|t| open.contains(&t.id)) {
        Some("open".into())
    } else if !plan.writes_record && !plan.updates_record && plan.copies == 0 && plan.extends == 0 && plan.markers == 0 {
        Some("nothing".into())
    } else if plan.writes_record && plan.copies == 0 && !plan.transcripts.iter().any(|t| t.exists_here) {
        Some("notInBackup".into())
    } else {
        None
    };
    Ok(plan)
}

#[derive(Clone, Debug, Default, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BackupRestoreDone {
    pub session: String,
    pub to: String,
    pub wrote_record: bool,
    pub transcripts: u64,
    /// Transcripts here that the backup's grew.
    pub extended: u64,
    pub files: u64,
    pub snapshot: Option<String>,
    pub errors: Vec<String>,
}

/// Put one session from a backup in an account. Claude must be closed. Without `update` whatever is already there
/// stays as it is; with it, a session already here is brought to the backup's (see `restore_plan`), and a transcript
/// is only ever replaced by one that adds to it. Only the fields that travel between accounts go in the record.
pub fn restore_session(
    ctx: &Ctx,
    root: &Path,
    id: &str,
    session: &str,
    to: &str,
    update: bool,
    unarchive: bool,
) -> Result<BackupRestoreDone> {
    desktop::require_closed(ctx, Duration::from_secs(10))?;
    let plan = restore_plan(ctx, root, id, session, to, update, unarchive)?;
    match plan.blocked.as_deref() {
        None => {}
        Some("open") => bail!("this session is open right now; close it first"),
        Some("notInBackup") => bail!("the backup does not hold this session's transcript"),
        Some(_) => bail!("this session is already here; nothing is written over"),
    }
    let backup = backup_folder(root, id)?;
    let target = find_partition(ctx, to)?;
    let records = backed_up_records(&backup);
    let remap = HomeRemap::detect(records.iter().map(|b| &b.data), &sessions_home(ctx));
    let Some(record) = records.into_iter().find(|r| r.uuid == session) else {
        bail!("this backup has no such session: {session}")
    };
    // From another home: the paths in it as they are under this one.
    let data = match &remap {
        Some(remap) => remap.record(&portable(&record.data)),
        None => portable(&record.data),
    };
    let _lock = Lock::acquire(ctx, Duration::from_secs(30))?;
    let mut done =
        BackupRestoreDone { session: session.to_string(), to: to.to_string(), ..BackupRestoreDone::default() };
    let mut actions = Vec::new();
    if plan.writes_record || plan.updates_record {
        // A mark newer than the record would make it go at the next sync: it comes out just newer.
        let mut newest = 0i128;
        for part in scan::discover(ctx, Surface::Code) {
            for (mark, tomb) in scan::scan_partition(ctx, &part).tombs {
                if mark == session || plan.transcripts.iter().any(|t| t.id == mark) {
                    newest = newest.max(tomb.ts_ms);
                }
            }
        }
        let existing = scan::scan_partition(ctx, &target).records.get(session).map(|r| r.mtime_ns);
        let mut write = Action::new(ActionKind::WriteRecord, &target, format!("local_{session}.json"));
        write.mtime_ns = Some(record.mtime_ns.max((newest + 1) * 1_000_000));
        write.additive = !plan.updates_record;
        // An update keeps the account's own fields and archive state (`desired_record`), unless asked to bring it out.
        write.extra = ActionExtra::Record {
            portable: Arc::new(data.clone()),
            expect_mtime_ns: existing,
            source_state: plan.unarchives,
        };
        actions.push(write);
    }
    let state = scan::scan_partition(ctx, &target);
    for mark in plan.transcripts.iter().map(|t| t.id.as_str()).chain([session]) {
        if state.tombs.contains_key(mark) {
            actions.push(Action::new(ActionKind::TrashTomb, &target, format!("deleted_{mark}")));
        }
    }
    // An archived session comes back archived: Desktop's archive hint names it too, as after a copy. One brought out
    // of the archive leaves the hint.
    if (plan.writes_record && record.data.get("isArchived") == Some(&Value::Bool(true))) || plan.unarchives {
        let mut finals: BTreeMap<String, Arc<Json>> =
            state.records.iter().filter_map(|(u, r)| r.data.clone().map(|d| (u.clone(), d))).collect();
        let existing = state.records.get(session).and_then(|r| r.data.as_deref());
        finals.insert(session.to_string(), Arc::new(desired_record_with(&data, existing, !plan.unarchives)));
        let payload = crate::sessions::archive_idx_payload(&finals);
        if state.archive_idx.as_deref() != Some(payload.as_slice()) {
            let mut hint = Action::new(ActionKind::WriteArchiveIdx, &target, ARCHIVE_IDX);
            hint.payload = Some(Arc::new(payload));
            actions.push(hint);
        }
    }
    // A record to write brings a snapshot of its own along.
    if actions.is_empty() {
        done.snapshot = Some(snapshot::take(ctx, "recover")?);
    }
    // A transcript here that the backup's grows takes its place, where it really is (a moved one keeps its link).
    if plan.extends > 0 {
        let here = transcripts_here(&ctx.paths);
        for transcript in plan.transcripts.iter().filter(|t| t.grows) {
            let at = locate(ctx, &backup, &here, &transcript.id, remap.as_ref());
            let (Some(source), Some(current)) = (at.source, at.current) else {
                continue;
            };
            let current = &current;
            if grows(current, &source)? {
                grow_into(&source, current)?;
                done.extended += 1;
                let beside = source.with_file_name(&transcript.id);
                if beside.is_dir() {
                    copy_missing(&beside, &current.with_file_name(&transcript.id), &mut done.files)?;
                }
            }
            if let Some(home) = claude_home(&ctx.paths) {
                let history = backup.join("dot-claude").join("file-history").join(&transcript.id);
                if history.is_dir() {
                    copy_missing(&history, &home.join("file-history").join(&transcript.id), &mut done.files)?;
                }
            }
        }
    }
    // The transcripts first: a listed session with nothing behind it opens empty. Always a real file: Claude does
    // not read a transcript behind a link.
    let here = transcripts_here(&ctx.paths);
    for transcript in plan.transcripts.iter().filter(|t| (t.in_backup || t.elsewhere) && !t.exists_here) {
        let at = locate(ctx, &backup, &here, &transcript.id, remap.as_ref());
        // From another home, with one here in the old home's folder: the longer of the two, so neither loses anything.
        let source = match (at.source, at.elsewhere) {
            (Some(source), Some(elsewhere)) => {
                if grows(&source, &elsewhere)? {
                    elsewhere
                } else {
                    source
                }
            }
            (Some(source), None) => source,
            (None, Some(elsewhere)) => elsewhere,
            (None, None) => continue,
        };
        let folder = at.folder.context("no folder")?;
        let (_, files) = place_transcript(ctx, &source, &transcript.id, &folder)?;
        done.transcripts += 1;
        done.files += files;
        if let Some(home) = claude_home(&ctx.paths) {
            let history = backup.join("dot-claude").join("file-history").join(&transcript.id);
            if history.is_dir() {
                copy_missing(&history, &home.join("file-history").join(&transcript.id), &mut done.files)?;
            }
        }
    }
    if !actions.is_empty() {
        let outcome = apply::apply_manual(ctx, &actions, "recover")?;
        done.wrote_record = outcome.written.iter().any(|name| name == &format!("local_{session}.json"));
        done.errors = outcome.errors;
        done.snapshot = outcome.snapshot;
        // The page only asks whether it worked.
        if let Some(first) = done.errors.first() {
            bail!("the session did not get back in the list: {first}");
        }
        // Claude opened meanwhile, so a deletion mark in the account it loaded stayed: the session
        // would go again. Once Claude is closed, the same restore takes the mark away.
        if outcome.skipped_loaded > 0 {
            return Err(desktop::NotReady::StillOpen.into());
        }
    } else if let Some(taken) = &done.snapshot {
        settle(ctx, taken)?;
    }
    Ok(done)
}

/// A snapshot taken by hand becomes the baseline if there is none yet, and old ones are pruned.
fn settle(ctx: &Ctx, snapshot_id: &str) -> Result<()> {
    let mut state = State::load(&ctx.paths);
    state.baseline.get_or_insert_with(|| snapshot_id.to_string());
    state.last_snapshot_at = fsx::now_secs();
    state.save(&ctx.paths)?;
    snapshot::prune(ctx, &state);
    Ok(())
}

// ------------------------------------------------------------------------ putting a transcript back

/// A new file made from `source`. An existing one stays as it is and the call fails.
fn clone_new(source: &Path, target: &Path) -> Result<()> {
    let name = target.file_name().context("no file name")?.to_string_lossy().into_owned();
    let temporary = target.with_file_name(format!("{}{}-{name}", fsx::TMP_PREFIX, std::process::id()));
    let _ = fs::remove_file(&temporary);
    fsx::clone_file(source, &temporary)?;
    // A link fails if the name is taken: a plain rename would write over it.
    let linked = fs::hard_link(&temporary, target);
    let _ = fs::remove_file(&temporary);
    linked.with_context(|| format!("not writing over {}", target.display()))
}

/// Copy what is not there yet, and only that.
fn copy_missing(source: &Path, target: &Path, copied: &mut u64) -> Result<()> {
    for entry in fs::read_dir(source).into_iter().flatten().flatten() {
        let Ok(kind) = entry.file_type() else { continue };
        let to = target.join(entry.file_name());
        if kind.is_dir() {
            copy_missing(&entry.path(), &to, copied)?;
        } else if kind.is_file() && fs::symlink_metadata(&to).is_err() {
            fsx::create_private_dir_all(target)?;
            clone_new(&entry.path(), &to)?;
            *copied += 1;
        }
    }
    Ok(())
}

/// A transcript, and what it came with, back in its project folder. Nothing already there is touched.
fn place_transcript(ctx: &Ctx, source: &Path, id: &str, folder: &str) -> Result<(PathBuf, u64)> {
    let root = ctx.paths.projects.first().map(PathBuf::as_path).context("no projects folder")?;
    fsx::create_private_dir_all(root)?;
    let folder_dir = root.join(folder);
    fsx::ensure_real_dir(&folder_dir, root)?;
    let target = folder_dir.join(format!("{id}.jsonl"));
    clone_new(source, &target)?;
    let mut copied = 1;
    let beside = source.with_file_name(id);
    let tree = folder_dir.join(id);
    if beside.is_dir() {
        copy_missing(&beside, &tree, &mut copied)?;
    }
    // Claude Code goes by the modified time. With the copy's old one, what was just put back would be
    // the first thing its next cleanup takes.
    let now = SystemTime::now();
    for piece in [&target, &tree] {
        if fs::symlink_metadata(piece).is_ok() {
            if let Err(error) = fsx::touch_tree(piece, now) {
                ctx.log(format!("{}: {error}", piece.display()));
            }
        }
    }
    Ok((target, copied))
}
