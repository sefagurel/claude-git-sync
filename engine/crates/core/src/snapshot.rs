//! Snapshots: copy-on-write clones of every index folder, taken before a change.

use crate::config::State;
use crate::ctx::Ctx;
use crate::fsx;
use crate::model::Surface;
use crate::scan;
use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use std::fs;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct SnapshotPart {
    pub surface: String,
    pub acct: String,
    pub org: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Manifest {
    pub id: String,
    pub reason: String,
    /// Seconds since the Unix epoch.
    pub created: f64,
    #[serde(default)]
    pub version: String,
    #[serde(default)]
    pub partitions: Vec<SnapshotPart>,
    /// Files that vanished meanwhile or could not be read, so are not in it.
    #[serde(default)]
    pub skipped: Vec<String>,
}

pub fn stamp() -> String {
    chrono::Local::now().format("%Y%m%d-%H%M%S").to_string()
}

/// Clone every index folder into a new snapshot. Returns its id.
pub fn take(ctx: &Ctx, reason: &str) -> Result<String> {
    let dir = ctx.paths.snapshots_dir();
    fsx::create_private_dir_all(&dir)?;
    let mut id = format!("{}-{reason}", stamp());
    let mut n = 1;
    while dir.join(&id).exists() {
        n += 1;
        id = format!("{}-{reason}-{n}", stamp());
    }
    let root = dir.join(&id);
    let taken = clone_all(ctx, &id, reason, &root);
    if taken.is_err() {
        let _ = fs::remove_dir_all(&root);
    }
    taken.map(|()| id)
}

fn clone_all(ctx: &Ctx, id: &str, reason: &str, root: &std::path::Path) -> Result<()> {
    fsx::create_private_dir_all(root)?;
    let mut saved = Vec::new();
    let mut skipped = Vec::new();
    for surface in Surface::ALL {
        for p in scan::discover(ctx, surface) {
            if p.is_link {
                continue;
            }
            let dst = root.join(surface.as_str()).join(&p.acct).join(&p.org);
            fsx::create_private_dir_all(dst.parent().unwrap())?;
            fsx::copy_tree_skipping(&p.path, &dst, &mut skipped).with_context(|| format!("snapshot of {}", p.path.display()))?;
            saved.push(SnapshotPart { surface: surface.as_str().into(), acct: p.acct, org: p.org });
        }
    }
    for path in &skipped {
        ctx.log(format!("snapshot {id}: left out {}", path.display()));
    }
    let manifest = Manifest {
        id: id.to_string(),
        reason: reason.to_string(),
        created: fsx::now_secs(),
        version: crate::VERSION.into(),
        partitions: saved,
        skipped: skipped.iter().map(|p| p.to_string_lossy().into_owned()).collect(),
    };
    fs::write(root.join("manifest.json"), serde_json::to_vec_pretty(&manifest)?)?;
    Ok(())
}

pub fn list(ctx: &Ctx) -> Vec<Manifest> {
    let Ok(entries) = fs::read_dir(ctx.paths.snapshots_dir()) else { return Vec::new() };
    let mut names: Vec<String> = entries.flatten().map(|e| e.file_name().to_string_lossy().into_owned()).collect();
    names.sort();
    names
        .into_iter()
        .filter_map(|n| {
            let raw = fs::read(ctx.paths.snapshots_dir().join(&n).join("manifest.json")).ok()?;
            serde_json::from_slice(&raw).ok()
        })
        .collect()
}

/// Keep the baseline plus the newest `keepSnapshots`; empty trash older than `trashDays`.
pub fn prune(ctx: &Ctx, state: &State) {
    let cfg = ctx.config();
    let snaps: Vec<Manifest> = list(ctx).into_iter().filter(|s| Some(&s.id) != state.baseline.as_ref()).collect();
    let excess = snaps.len().saturating_sub(cfg.keep_snapshots);
    for s in snaps.iter().take(excess) {
        let _ = fs::remove_dir_all(ctx.paths.snapshots_dir().join(&s.id));
    }
    // A folder with no manifest is a snapshot that a crash cut short. Callers hold the lock, so no
    // run is still writing it.
    for e in fs::read_dir(ctx.paths.snapshots_dir()).into_iter().flatten().flatten() {
        if e.path().is_dir() && !e.path().join("manifest.json").exists() {
            let _ = fs::remove_dir_all(e.path());
        }
    }
    empty_old_trash(ctx);
}

/// Empty trash older than `trashDays`. Also when no sync has anything to do for a long time: what lies
/// there may be a saved sign-in or a key.
pub fn empty_old_trash(ctx: &Ctx) {
    let cfg = ctx.config();
    let max_age = fsx::seconds(cfg.trash_days * 86400.0);
    if let Ok(entries) = fs::read_dir(ctx.paths.trash_dir()) {
        for e in entries.flatten() {
            let old = e
                .metadata()
                .and_then(|m| m.modified())
                .ok()
                .and_then(|t| t.elapsed().ok())
                .is_some_and(|age| age > max_age);
            if old {
                let _ = fs::remove_dir_all(e.path());
            }
        }
    }
}

