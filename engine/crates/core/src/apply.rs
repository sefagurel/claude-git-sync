//! Carrying out a plan.

use crate::config::State;
use crate::ctx::Ctx;
use crate::desktop;
use crate::fsx;
use crate::model::*;
use crate::snapshot;
use anyhow::{bail, Result};
use serde_json::Value;
use std::collections::BTreeMap;
use std::fs::{self, File, OpenOptions};
use std::path::PathBuf;
use std::time::{Duration, Instant};

/// Exclusive lock on `<state>/lock`, shared with every other cc-same process (and the
/// original Python prototype, which used `flock` on the same file).
pub struct Lock {
    file: File,
}

impl Lock {
    pub fn acquire(ctx: &Ctx, timeout: Duration) -> Result<Lock> {
        Lock::acquire_at(&ctx.paths.lock_file(), timeout)
    }

    /// The same kind of lock on another file in the state folder.
    pub fn acquire_at(path: &std::path::Path, timeout: Duration) -> Result<Lock> {
        if let Some(dir) = path.parent() {
            fsx::create_private_dir_all(dir)?;
        }
        // Read and write access: Windows' LockFileEx refuses a handle opened only to append.
        let file = OpenOptions::new().read(true).write(true).create(true).truncate(false).open(path)?;
        let deadline = Instant::now() + timeout;
        loop {
            if os_lock::try_lock(&file)? {
                return Ok(Lock { file });
            }
            if Instant::now() >= deadline {
                bail!("another cc-same run is in progress");
            }
            std::thread::sleep(Duration::from_millis(200));
        }
    }
}

impl Drop for Lock {
    fn drop(&mut self) {
        os_lock::unlock(&self.file);
    }
}

mod os_lock {
    use std::fs::File;
    use std::io;

    #[cfg(unix)]
    pub fn try_lock(f: &File) -> io::Result<bool> {
        use std::os::unix::io::AsRawFd;
        if unsafe { libc::flock(f.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0 {
            return Ok(true);
        }
        let e = io::Error::last_os_error();
        if e.raw_os_error() == Some(libc::EWOULDBLOCK) {
            Ok(false)
        } else {
            Err(e)
        }
    }

    #[cfg(unix)]
    pub fn unlock(f: &File) {
        use std::os::unix::io::AsRawFd;
        unsafe { libc::flock(f.as_raw_fd(), libc::LOCK_UN) };
    }

    #[cfg(windows)]
    pub fn try_lock(f: &File) -> io::Result<bool> {
        use std::os::windows::io::AsRawHandle;
        use windows_sys::Win32::Storage::FileSystem::{LockFileEx, LOCKFILE_EXCLUSIVE_LOCK, LOCKFILE_FAIL_IMMEDIATELY};
        let mut overlapped = unsafe { std::mem::zeroed() };
        let flags = LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY;
        if unsafe { LockFileEx(f.as_raw_handle() as _, flags, 0, u32::MAX, u32::MAX, &mut overlapped) } != 0 {
            return Ok(true);
        }
        let e = io::Error::last_os_error();
        if e.raw_os_error() == Some(33) {
            Ok(false) // ERROR_LOCK_VIOLATION: someone else holds it
        } else {
            Err(e)
        }
    }

    #[cfg(windows)]
    pub fn unlock(f: &File) {
        use std::os::windows::io::AsRawHandle;
        use windows_sys::Win32::Storage::FileSystem::UnlockFileEx;
        let mut overlapped = unsafe { std::mem::zeroed() };
        unsafe { UnlockFileEx(f.as_raw_handle() as _, 0, u32::MAX, u32::MAX, &mut overlapped) };
    }
}

/// Counts of what one run did.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Outcome {
    pub applied: BTreeMap<ActionKind, usize>,
    /// Of the records written, how many were new to their index.
    pub added: usize,
    /// In a run by hand, the records actually written (their file names).
    pub written: Vec<String>,
    pub skipped_loaded: usize,
    pub errors: Vec<String>,
    /// Sessions copied into an index Claude has loaded (visible after a restart).
    pub seeded_while_loaded: BTreeMap<String, usize>,
    pub deferred: usize,
    /// The snapshot taken right before this run's changes.
    pub snapshot: Option<String>,
    /// Changes to the folder that stands for the other Macs, which no one needs to hear about.
    pub to_hub: usize,
    /// What changed in each account folder, for the log.
    pub per_folder: BTreeMap<String, BTreeMap<ActionKind, usize>>,
}

impl Outcome {
    pub fn applied_total(&self) -> usize {
        self.applied.values().sum()
    }

}

fn trash_target(ctx: &Ctx, p: &Partition, name: &str, stamp: &str) -> PathBuf {
    let base = ctx.paths.trash_dir().join(stamp).join(p.surface.as_str()).join(&p.acct).join(&p.org).join(name);
    fsx::unique_path(base)
}

fn execute(ctx: &Ctx, a: &Action, stamp: &str) -> Result<bool> {
    let base = &a.part.path;
    let target = base.join(&a.name);
    match a.kind {
        ActionKind::WriteRecord => {
            let ActionExtra::Record { portable, expect_mtime_ns, source_state } = &a.extra else {
                bail!("record action without data")
            };
            let mut existing = None;
            if !a.additive {
                let md = match fs::symlink_metadata(&target) {
                    Ok(md) => md,
                    Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(false),
                    Err(e) => return Err(e.into()),
                };
                if !md.is_file() || Some(fsx::mtime_ns(&md)) != *expect_mtime_ns {
                    return Ok(false); // changed since planning; the next pass decides again
                }
                match fsx::read_json(&target, MAX_RECORD_BYTES)? {
                    Value::Object(m) => existing = Some(m),
                    _ => return Ok(false),
                }
            }
            let out = desired_record_with(portable, existing.as_ref(), !*source_state);
            let body = serde_json::to_vec(&Value::Object(out))?;
            Ok(fsx::atomic_write(&target, &body, a.mtime_ns, a.additive)?)
        }
        ActionKind::WriteTomb | ActionKind::WriteCollection | ActionKind::WriteArchiveIdx => {
            if let Some(parent) = target.parent() {
                fsx::ensure_real_dir(parent, base)?;
            }
            let payload = a.payload.as_deref().map(Vec::as_slice).unwrap_or_default();
            Ok(fsx::atomic_write(&target, payload, a.mtime_ns, a.additive)?)
        }
        ActionKind::TrashRecord | ActionKind::TrashTomb => {
            let md = match fs::symlink_metadata(&target) {
                Ok(md) => md,
                Err(_) => return Ok(false),
            };
            if !md.is_file() {
                bail!("unexpected file type: {}", target.display());
            }
            fsx::move_path(&target, &trash_target(ctx, &a.part, &a.name, stamp))?;
            Ok(true)
        }
    }
}

/// Carry out actions someone asked for by hand, after a snapshot. The caller holds the lock. New
/// files may go into an index Claude has loaded, since it leaves them alone until it next loads
/// the list; anything else waits, and counts as skipped.
pub fn apply_manual(ctx: &Ctx, actions: &[Action], reason: &str) -> Result<Outcome> {
    let mut out = Outcome::default();
    if actions.is_empty() {
        return Ok(out);
    }
    let mut state = State::load(&ctx.paths);
    let id = snapshot::take(ctx, reason)?;
    ctx.debug(format!("snapshot: {id}"));
    out.snapshot = Some(id.clone());
    state.baseline.get_or_insert(id);
    state.last_snapshot_at = fsx::now_secs();
    let stamp = snapshot::stamp();
    for a in actions {
        // Claude may have opened this account since the plan was made.
        let fresh = desktop::detect(ctx);
        if fresh.loaded(&a.part) && !a.additive {
            out.skipped_loaded += 1;
            continue;
        }
        match execute(ctx, a, &stamp) {
            Ok(true) => {
                *out.applied.entry(a.kind).or_default() += 1;
                out.added += usize::from(a.kind == ActionKind::WriteRecord && a.additive);
                if a.kind == ActionKind::WriteRecord {
                    out.written.push(a.name.clone());
                    if fresh.loaded(&a.part) {
                        *out.seeded_while_loaded.entry(a.part.key()).or_default() += 1;
                    }
                }
            }
            Ok(false) => {}
            Err(e) => {
                let msg = format!("{:?} {}/{}: {e}", a.kind, a.part.label(), a.name);
                ctx.log(format!("error: {msg}"));
                out.errors.push(msg);
            }
        }
    }
    state.save(&ctx.paths)?;
    snapshot::prune(ctx, &state);
    Ok(out)
}

