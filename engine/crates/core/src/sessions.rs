//! Copying chosen sessions from one account to another, apart from a sync.

use crate::apply::{self, Lock, Outcome};
use crate::ctx::Ctx;
use crate::desktop;
use crate::fsx;
use crate::project_group;
use crate::model::*;
use crate::scan;
use anyhow::{bail, Context, Result};
use serde::Serialize;
use serde_json::{Map, Value};
use std::collections::BTreeMap;
use std::sync::Arc;
use std::time::Duration;

/// A session's state in the target, for someone choosing what to copy.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum CopyStatus {
    Missing,
    Same,
    /// Copying brings the target up to date.
    OlderInTarget,
    /// Copying replaces the target's copy with an older one.
    NewerInTarget,
    /// The target's copy cannot be read, so it is left alone.
    UnreadableInTarget,
}

/// Why a chosen session was not copied.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Skip {
    NotFound,
    Same,
    UnreadableInTarget,
    /// Claude has the target loaded, and copying would change more than add a file.
    ClaudeHasItOpen,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Skipped {
    pub session: String,
    pub title: Option<String>,
    pub why: Skip,
}

#[derive(Clone, Debug, Default)]
pub struct CopyPlan {
    pub actions: Vec<Action>,
    /// The sessions the actions write.
    pub sessions: Vec<String>,
    /// Sessions this copy makes to stand for a Claude project in the target (`project_group`).
    pub placeholders: Vec<String>,
    /// Their histories, written before the records.
    pub stand_ins: Vec<(String, project_group::Group)>,
    pub skipped: Vec<Skipped>,
    pub target_loaded: bool,
}

/// The `<account>/<org>` folder `key` names.
pub fn find_partition(ctx: &Ctx, key: &str) -> Result<Partition> {
    let Some(p) = scan::discover(ctx, Surface::Code).into_iter().find(|p| p.key() == key) else {
        bail!("no such account folder: {key}");
    };
    if p.is_link {
        bail!("{}: symlinked folder, Claude cannot save sessions through it (run fix-symlinks)", p.label());
    }
    Ok(p)
}

fn title_of(r: &Record) -> Option<String> {
    r.data.as_deref()?.get("title")?.as_str().map(str::to_string)
}

/// How far a session's conversation has come, as its record tells: the transcript in use, the ones it
/// went on from and when it left them, its last activity and the turns it completed.
struct Progress<'a> {
    current: Option<&'a str>,
    prior: Vec<&'a str>,
    left_at: Option<&'a Map<String, Value>>,
    last_activity: Option<i64>,
    turns: Option<i64>,
    title: Option<&'a str>,
}

impl Progress<'_> {
    /// When it moved on from `transcript`: as it noted, or at the latest at its last activity.
    fn left(&self, transcript: &str) -> Option<i64> {
        self.left_at.and_then(|m| m.get(transcript)).and_then(Value::as_i64).or(self.last_activity)
    }
}

fn progress(d: &Json) -> Progress<'_> {
    Progress {
        current: d.get("cliSessionId").and_then(Value::as_str),
        prior: d.get("priorCliSessionIds").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str).collect(),
        left_at: d.get("priorCliSessionLeftAt").and_then(Value::as_object),
        last_activity: d.get("lastActivityAt").and_then(Value::as_i64),
        turns: d.get("completedTurns").and_then(Value::as_i64),
        title: d.get("title").and_then(Value::as_str),
    }
}

/// Whose conversation is further on.
enum Lead {
    Source,
    Target,
    /// One went on from a transcript the other kept going in: each has something of its own.
    Both,
}

/// First the transcripts: the one a record went on from is behind it, unless the other record kept
/// going in it after that. Then the last activity, then the completed turns.
fn further(source: &Progress, target: &Progress) -> Option<Lead> {
    if let (Some(s), Some(t)) = (source.current, target.current) {
        if s != t {
            let kept_on = |moved: &Progress, stayed: &Progress, transcript: &str| {
                matches!((stayed.last_activity, moved.left(transcript)), (Some(last), Some(left)) if last > left + 1_000)
            };
            if source.prior.contains(&t) {
                return Some(if kept_on(source, target, t) { Lead::Both } else { Lead::Source });
            }
            if target.prior.contains(&s) {
                return Some(if kept_on(target, source, s) { Lead::Both } else { Lead::Target });
            }
        }
    }
    if let (Some(s), Some(t)) = (source.last_activity, target.last_activity) {
        if s != t {
            return Some(if s > t { Lead::Source } else { Lead::Target });
        }
    }
    if let (Some(s), Some(t)) = (source.turns, target.turns) {
        if s != t {
            return Some(if s > t { Lead::Source } else { Lead::Target });
        }
    }
    None
}

/// Claude rewrites a record for what is not the conversation (focusing it, its notes, its settings),
/// so the file's time alone can make an older conversation look newer: the conversation decides. The
/// file's time decides only when the records do not tell.
pub(crate) fn status_of(source: &Record, target: Option<&Record>) -> CopyStatus {
    let by_time = |t: &Record| if t.mtime_ns > source.mtime_ns { CopyStatus::NewerInTarget } else { CopyStatus::OlderInTarget };
    match target {
        None => CopyStatus::Missing,
        Some(t) if t.data.is_none() => CopyStatus::UnreadableInTarget,
        Some(t) if t.data == source.data => CopyStatus::Same,
        Some(t) => {
            let (Some(sd), Some(td)) = (source.data.as_deref(), t.data.as_deref()) else { return by_time(t) };
            let (s, d) = (progress(sd), progress(td));
            match further(&s, &d) {
                Some(Lead::Source) => CopyStatus::OlderInTarget,
                // Copying would put the target's own part out of the list: it is told as newer.
                Some(Lead::Target | Lead::Both) => CopyStatus::NewerInTarget,
                None => {
                    // The same conversation and title: what differs is only what Claude keeps about the
                    // window, or the target's own archive state, which copying keeps. Nothing to bring over.
                    let same = s.current.is_some()
                        && s.current == d.current
                        && s.last_activity.is_some()
                        && s.last_activity == d.last_activity
                        && s.turns == d.turns
                        && s.title == d.title;
                    if same {
                        CopyStatus::Same
                    } else {
                        by_time(t)
                    }
                }
            }
        }
    }
}

/// Where each readable session of `from` stands in `to`.
pub fn compare(ctx: &Ctx, from: &str, to: &str) -> Result<BTreeMap<String, CopyStatus>> {
    let source = scan::scan_partition(ctx, &find_partition(ctx, from)?);
    let target = scan::scan_partition(ctx, &find_partition(ctx, to)?);
    Ok(source
        .records
        .iter()
        .filter(|(_, r)| r.data.is_some())
        .map(|(u, r)| (u.clone(), status_of(r, target.records.get(u))))
        .collect())
}

/// What copying `sessions` from `from` to `to` would do. Reads only.
pub fn plan_copy(ctx: &Ctx, from: &str, to: &str, sessions: &[String], groups: &[project_group::Group]) -> Result<CopyPlan> {
    if from == to {
        bail!("the source and the target are the same");
    }
    let source_part = find_partition(ctx, from)?;
    let target_part = find_partition(ctx, to)?;
    let source = scan::scan_partition(ctx, &source_part);
    let target = scan::scan_partition(ctx, &target_part);
    if let Some(err) = source.error.as_ref().or(target.error.as_ref()) {
        bail!("{err}");
    }
    let loaded = desktop::detect(ctx).loaded(&target_part);
    // Markers anywhere can delete a session at the next sync, not only the target's.
    let mut newest_marker: BTreeMap<String, i128> = BTreeMap::new();
    for part in scan::discover(ctx, Surface::Code) {
        for (id, tomb) in scan::scan_partition(ctx, &part).tombs {
            let newest = newest_marker.entry(id).or_insert(tomb.ts_ms);
            *newest = (*newest).max(tomb.ts_ms);
        }
    }
    let mut plan = CopyPlan { target_loaded: loaded, ..CopyPlan::default() };
    let mut finals: BTreeMap<String, Arc<Json>> =
        target.records.iter().filter_map(|(u, r)| r.data.clone().map(|d| (u.clone(), d))).collect();
    // Claude Projects threads go under the session that stands for their project in the target.
    let latest = target
        .records
        .values()
        .filter_map(|r| r.data.as_deref())
        .max_by_key(|d| d.get("lastActivityAt").and_then(Value::as_i64).unwrap_or(0));
    let now_ms = (fsx::now_secs() * 1000.0) as i64;
    let mut under: BTreeMap<String, (String, Option<String>)> = BTreeMap::new();
    for group in groups {
        let chosen: Vec<&String> = group.children.keys().filter(|c| sessions.contains(*c)).collect();
        if chosen.is_empty() {
            continue;
        }
        let id = project_group::session_id(to, &group.channel);
        // Deleted there: it stays deleted, and the threads go over on their own.
        if target.tombs.contains_key(&id) {
            continue;
        }
        if !target.records.contains_key(&id) {
            let data = Arc::new(project_group::record(&id, group, latest, now_ms));
            let mut write = Action::new(ActionKind::WriteRecord, &target_part, format!("local_{id}.json"));
            write.mtime_ns = Some(i128::from(now_ms) * 1_000_000);
            write.additive = true;
            write.extra = ActionExtra::Record { portable: data.clone(), expect_mtime_ns: None, source_state: false };
            plan.actions.push(write);
            finals.insert(id.clone(), data);
            plan.placeholders.push(id.clone());
            plan.stand_ins.push((id.clone(), group.clone()));
        }
        for child in chosen {
            under.insert(child.clone(), (format!("local_{id}"), group.children[child].clone()));
        }
    }
    for session in sessions {
        let skip = |plan: &mut CopyPlan, title, why| {
            plan.skipped.push(Skipped { session: session.clone(), title, why });
        };
        let Some(record) = source.records.get(session).filter(|r| r.data.is_some()) else {
            skip(&mut plan, None, Skip::NotFound);
            continue;
        };
        let title = title_of(record);
        let existing = target.records.get(session);
        let status = status_of(record, existing);
        if status == CopyStatus::UnreadableInTarget {
            skip(&mut plan, title, Skip::UnreadableInTarget);
            continue;
        }
        let mut data = record.data.clone().unwrap();
        // Under its project's session, by the name it has in the project; a copy made before gets them too.
        let mut regroup = false;
        if let Some((parent, name)) = under.get(session) {
            let mut m = (*data).clone();
            m.insert("displayParentSessionId".into(), Value::from(parent.as_str()));
            if let Some(name) = name {
                m.insert("title".into(), Value::from(name.as_str()));
                m.insert("titleSource".into(), Value::from("user"));
            }
            regroup = existing
                .and_then(|e| e.data.as_deref())
                .is_some_and(|d| ["displayParentSessionId", "title"].iter().any(|k| d.get(*k) != m.get(*k)));
            data = Arc::new(m);
        }
        let mut ids = transcript_ids(&data);
        ids.insert(session.clone());
        let markers: Vec<&String> = ids.iter().filter(|id| target.tombs.contains_key(*id)).collect();
        // A marker newer than the session would delete the copy at the next sync, as a copy keeps
        // the time of its source. Having been asked for, it comes out just newer than the marker,
        // whatever happens to the marker itself.
        let current = existing.map_or(record.mtime_ns, |e| e.mtime_ns.max(record.mtime_ns));
        let doomed = newest_marker.get(session).map(|ts| (ts + 1) * 1_000_000).filter(|after| *after > current);
        let same = status == CopyStatus::Same && doomed.is_none() && !regroup;
        if same && markers.is_empty() {
            skip(&mut plan, title, Skip::Same);
            continue;
        }
        if loaded && (existing.is_some() || !markers.is_empty()) {
            skip(&mut plan, title, Skip::ClaudeHasItOpen);
            continue;
        }
        if same {
            skip(&mut plan, title, Skip::Same);
        } else {
            let mut write = Action::new(ActionKind::WriteRecord, &target_part, format!("local_{session}.json"));
            write.mtime_ns = Some(doomed.unwrap_or(record.mtime_ns));
            write.src = Some(source_part.clone());
            write.additive = existing.is_none();
            write.extra = ActionExtra::Record {
                portable: data.clone(),
                expect_mtime_ns: existing.map(|e| e.mtime_ns),
                source_state: false,
            };
            plan.actions.push(write);
            // The archive hint follows what will be on disk: the target keeps its own archive state.
            let kept = desired_record(&data, existing.and_then(|e| e.data.as_deref()));
            finals.insert(session.clone(), Arc::new(kept));
            plan.sessions.push(session.clone());
        }
        for id in markers {
            plan.actions.push(Action::new(ActionKind::TrashTomb, &target_part, format!("deleted_{id}")));
        }
    }
    if !loaded && !plan.actions.is_empty() {
        let any_archived = finals.values().any(|d| d.get("isArchived") == Some(&Value::Bool(true)));
        let payload = archive_idx_payload(&finals);
        if (target.archive_idx.is_some() || any_archived) && target.archive_idx.as_deref() != Some(payload.as_slice()) {
            let mut hint = Action::new(ActionKind::WriteArchiveIdx, &target_part, ARCHIVE_IDX);
            hint.payload = Some(Arc::new(payload));
            plan.actions.push(hint);
        }
    }
    Ok(plan)
}

/// The session ids among records written, in a run by hand.
pub fn written_sessions(out: &Outcome) -> Vec<String> {
    out.written.iter().filter_map(|n| n.strip_prefix("local_")?.strip_suffix(".json")).map(str::to_string).collect()
}

/// Copy `sessions` from `from` to `to`, keeping the target's own account-bound fields. Claude Projects threads in
/// `groups` go under the session that stands for their project there, made now if it is not there.
pub fn copy(
    ctx: &Ctx,
    from: &str,
    to: &str,
    sessions: &[String],
    groups: &[project_group::Group],
) -> Result<(CopyPlan, Outcome)> {
    let _lock = Lock::acquire(ctx, Duration::from_secs(30))?;
    let plan = plan_copy(ctx, from, to, sessions, groups)?;
    // A stand-in's history first: a listed session with nothing behind it opens empty.
    if !plan.stand_ins.is_empty() {
        let projects = ctx.paths.projects.first().context("no projects folder")?;
        for (id, group) in &plan.stand_ins {
            project_group::write_transcript(projects, id, group)?;
        }
    }
    let out = apply::apply_manual(ctx, &plan.actions, "copy")?;
    Ok((plan, out))
}

/// Same bytes Desktop writes: `{"v":1,"archived":[sorted "local_<uuid>" ids]}`.
pub(crate) fn archive_idx_payload(records: &BTreeMap<String, Arc<Json>>) -> Vec<u8> {
    let mut ids: Vec<String> = records
        .iter()
        .filter(|(_, d)| d.get("isArchived") == Some(&Value::Bool(true)))
        .map(|(u, _)| format!("local_{u}"))
        .filter(|id| id[6..].bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-'))
        .collect();
    ids.sort();
    let mut m = Map::new();
    m.insert("v".into(), Value::from(1));
    m.insert("archived".into(), Value::from(ids));
    serde_json::to_vec(&Value::Object(m)).unwrap()
}
