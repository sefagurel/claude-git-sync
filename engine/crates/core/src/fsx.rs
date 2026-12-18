//! Careful file-system primitives: never follow symlinks, write atomically, keep mtimes,
//! clone instead of copy where the file system allows it.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

/// Prefix of our temporary files. Desktop ignores anything not named `local_*`/`deleted_*`.
pub const TMP_PREFIX: &str = ".cc-same-tmp-";

pub fn to_ns(t: SystemTime) -> i128 {
    match t.duration_since(UNIX_EPOCH) {
        Ok(d) => d.as_nanos() as i128,
        Err(e) => -(e.duration().as_nanos() as i128),
    }
}

pub fn from_ns(ns: i128) -> SystemTime {
    if ns >= 0 {
        UNIX_EPOCH + Duration::from_nanos(ns as u64)
    } else {
        UNIX_EPOCH - Duration::from_nanos(ns.unsigned_abs() as u64)
    }
}

pub fn mtime_ns(md: &fs::Metadata) -> i128 {
    md.modified().map(to_ns).unwrap_or(0)
}

pub fn now_secs() -> f64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0)
}

pub fn other(msg: impl Into<String>) -> io::Error {
    io::Error::other(msg.into())
}

#[cfg(unix)]
pub fn nlink(md: &fs::Metadata) -> u64 {
    use std::os::unix::fs::MetadataExt;
    md.nlink()
}

#[cfg(not(unix))]
pub fn nlink(_md: &fs::Metadata) -> u64 {
    1
}

#[cfg(unix)]
pub fn mode(md: &fs::Metadata) -> u32 {
    use std::os::unix::fs::PermissionsExt;
    md.permissions().mode() & 0o777
}

#[cfg(not(unix))]
pub fn mode(_md: &fs::Metadata) -> u32 {
    0o644
}

fn open_nofollow(path: &Path) -> io::Result<File> {
    let mut opts = OpenOptions::new();
    opts.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.custom_flags(libc::O_NOFOLLOW);
    }
    #[cfg(not(unix))]
    if fs::symlink_metadata(path)?.file_type().is_symlink() {
        return Err(other(format!("refusing to read through a symlink: {}", path.display())));
    }
    opts.open(path)
}

/// Read a regular file without following a symlink at the leaf, up to `limit` bytes.
pub fn read_limited(path: &Path, limit: u64) -> io::Result<Vec<u8>> {
    let f = open_nofollow(path)?;
    let len = f.metadata()?.len();
    if len > limit {
        return Err(other("file too large"));
    }
    let mut buf = Vec::with_capacity(len as usize + 1);
    f.take(limit + 1).read_to_end(&mut buf)?;
    if buf.len() as u64 > limit {
        return Err(other("file too large"));
    }
    Ok(buf)
}

pub fn read_json(path: &Path, limit: u64) -> anyhow::Result<serde_json::Value> {
    Ok(serde_json::from_slice(&read_limited(path, limit)?)?)
}

pub fn is_symlink(path: &Path) -> bool {
    fs::symlink_metadata(path).map(|m| m.file_type().is_symlink()).unwrap_or(false)
}

/// Where a link to one's own moved transcript really is: some keep `~/.claude/projects/<folder>/<id>.jsonl` (or the
/// session's folder beside it) in a project and leave a link behind. Followed only to a file (or folder) of the same
/// name (the session's id), inside the home folder and owned by the user, so a link cannot pull in anything else
/// (`~/.ssh/...`, another user's files). The folder may be named otherwise: once a session's folder changes, Claude
/// Code looks for it under the new folder's name while the moved file stays under the old one. `None` for anything
/// else, a plain file included.
pub fn own_link_target(link: &Path, want_dir: bool, home: &Path) -> Option<PathBuf> {
    // Only a session's own name: `<uuid>.jsonl` for a transcript, `<uuid>` for a folder.
    let name = link.file_name()?.to_str()?;
    let stem = if want_dir { Some(name) } else { name.strip_suffix(".jsonl") };
    if !stem.is_some_and(crate::model::is_uuid) || !is_symlink(link) {
        return None;
    }
    let real = fs::canonicalize(link).ok()?;
    let md = fs::metadata(&real).ok()?;
    if (want_dir && !md.is_dir()) || (!want_dir && !md.is_file()) {
        return None;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        // SAFETY: getuid has no preconditions and cannot fail.
        if md.uid() != unsafe { libc::getuid() } {
            return None;
        }
    }
    let home = fs::canonicalize(home).ok()?;
    if !real.starts_with(&home) || real == home {
        return None;
    }
    (real.file_name() == link.file_name()).then_some(real)
}

pub fn set_mtime(file: &File, mtime_ns: i128) -> io::Result<()> {
    file.set_modified(from_ns(mtime_ns))
}

#[cfg(unix)]
fn set_private(file: &File) -> io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    file.set_permissions(fs::Permissions::from_mode(0o600))
}

#[cfg(not(unix))]
fn set_private(_file: &File) -> io::Result<()> {
    Ok(())
}

/// Write `payload` to `path` through a temporary file in the same folder, fsync it, give it
/// `mtime_ns`, then rename it into place. With `no_clobber` an existing file is left alone and
/// `Ok(false)` is returned. Never writes through a symlink.
pub fn atomic_write(path: &Path, payload: &[u8], mtime_ns: Option<i128>, no_clobber: bool) -> io::Result<bool> {
    if is_symlink(path) {
        return Err(other(format!("refusing to write through a symlink: {}", path.display())));
    }
    let dir = path.parent().ok_or_else(|| other("no parent directory"))?;
    let mut tmp = tempfile::Builder::new().prefix(TMP_PREFIX).tempfile_in(dir)?;
    tmp.write_all(payload)?;
    tmp.as_file().sync_all()?;
    set_private(tmp.as_file())?;
    if let Some(ns) = mtime_ns {
        set_mtime(tmp.as_file(), ns)?;
    }
    if no_clobber {
        match tmp.persist_noclobber(path) {
            Ok(_) => {}
            Err(e) if e.error.kind() == io::ErrorKind::AlreadyExists => return Ok(false),
            Err(e) => return Err(e.error),
        }
    } else {
        tmp.persist(path).map_err(|e| e.error)?;
    }
    // Windows may bump the time when the handle closes; set it again on the final file.
    #[cfg(windows)]
    if let Some(ns) = mtime_ns {
        set_mtime(&OpenOptions::new().write(true).open(path)?, ns)?;
    }
    Ok(true)
}

#[cfg(unix)]
fn mkdir_private(path: &Path) -> io::Result<()> {
    use std::os::unix::fs::DirBuilderExt;
    fs::DirBuilder::new().mode(0o700).create(path)
}

#[cfg(not(unix))]
fn mkdir_private(path: &Path) -> io::Result<()> {
    fs::create_dir(path)
}

pub fn create_private_dir_all(path: &Path) -> io::Result<()> {
    if path.is_dir() {
        return Ok(());
    }
    if let Some(parent) = path.parent() {
        create_private_dir_all(parent)?;
    }
    match mkdir_private(path) {
        Err(e) if e.kind() != io::ErrorKind::AlreadyExists => Err(e),
        _ => Ok(()),
    }
}

/// A folder only its owner can enter, whatever it was before. Refuses a symlink.
pub fn make_private_dir(path: &Path) -> io::Result<()> {
    if is_symlink(path) {
        return Err(other(format!("not a real directory: {}", path.display())));
    }
    create_private_dir_all(path)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(path, fs::Permissions::from_mode(0o700))?;
    }
    Ok(())
}

/// `mkdir -p` below `root` that refuses symlinked or non-directory components.
pub fn ensure_real_dir(path: &Path, root: &Path) -> io::Result<()> {
    let rel = path.strip_prefix(root).map_err(|_| other(format!("path escapes its root: {}", path.display())))?;
    let mut cur = root.to_path_buf();
    for c in rel.components() {
        cur.push(c);
        match fs::symlink_metadata(&cur) {
            Ok(md) if md.file_type().is_symlink() || !md.is_dir() => {
                return Err(other(format!("not a real directory: {}", cur.display())));
            }
            Ok(_) => {}
            Err(e) if e.kind() == io::ErrorKind::NotFound => mkdir_private(&cur)?,
            Err(e) => return Err(e),
        }
    }
    Ok(())
}

/// Copy-on-write clone (APFS, Btrfs, XFS, ReFS) or a plain copy, then restore mode and mtime.
pub fn clone_file(src: &Path, dst: &Path) -> io::Result<()> {
    let md = fs::symlink_metadata(src)?;
    if !md.is_file() {
        return Err(other(format!("not a regular file: {}", src.display())));
    }
    reflink_copy::reflink_or_copy(src, dst)?;
    let f = open_for_times(dst)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        f.set_permissions(fs::Permissions::from_mode(mode(&md)))?;
    }
    set_mtime(&f, mtime_ns(&md))
}

/// A handle to change a file's time and mode with. For its owner a read handle is enough, and it is
/// all a read-only file can be opened with.
fn open_for_times(path: &Path) -> io::Result<File> {
    #[cfg(unix)]
    return File::open(path);
    #[cfg(not(unix))]
    return OpenOptions::new().write(true).open(path);
}

/// Give a file, or everything in a folder, this time. Links are left alone.
pub fn touch_tree(path: &Path, now: SystemTime) -> io::Result<()> {
    let md = fs::symlink_metadata(path)?;
    if md.is_dir() {
        for entry in fs::read_dir(path)? {
            touch_tree(&entry?.path(), now)?;
        }
    } else if md.is_file() {
        open_for_times(path)?.set_modified(now)?;
    }
    Ok(())
}

/// Recursively clone `src` into `dst` (which must not exist). Symlinks inside are recreated
/// as symlinks on Unix and skipped elsewhere; they are never followed.
pub fn copy_tree(src: &Path, dst: &Path) -> io::Result<()> {
    mkdir_private(dst)?;
    for entry in fs::read_dir(src)? {
        let entry = entry?;
        let ft = entry.file_type()?;
        let to = dst.join(entry.file_name());
        if ft.is_symlink() {
            #[cfg(unix)]
            std::os::unix::fs::symlink(fs::read_link(entry.path())?, &to)?;
        } else if ft.is_dir() {
            copy_tree(&entry.path(), &to)?;
        } else if ft.is_file() {
            clone_file(&entry.path(), &to)?;
        }
    }
    Ok(())
}

/// `copy_tree` for a folder something else writes to. What vanished meanwhile or cannot be read is
/// left out and named in `skipped`; anything else (a full disk) stops it.
pub fn copy_tree_skipping(src: &Path, dst: &Path, skipped: &mut Vec<PathBuf>) -> io::Result<()> {
    copy_tree_leaving_out(src, dst, skipped, &|_| false, &mut Vec::new())
}

/// Whether a copy can go on without this file: it vanished, or cannot be read.
pub fn passable(e: &io::Error) -> bool {
    matches!(e.kind(), io::ErrorKind::NotFound | io::ErrorKind::PermissionDenied)
}

/// `copy_tree_skipping`, and what `leave_out` says by name stays out too, named in `left_out`.
pub fn copy_tree_leaving_out(
    src: &Path,
    dst: &Path,
    skipped: &mut Vec<PathBuf>,
    leave_out: &dyn Fn(&str) -> bool,
    left_out: &mut Vec<PathBuf>,
) -> io::Result<()> {
    mkdir_private(dst)?;
    let entries = match fs::read_dir(src) {
        Ok(entries) => entries,
        Err(e) if passable(&e) => {
            skipped.push(src.to_path_buf());
            return Ok(());
        }
        Err(e) => return Err(e),
    };
    for entry in entries {
        let entry = entry?;
        let (from, to) = (entry.path(), dst.join(entry.file_name()));
        if leave_out(&entry.file_name().to_string_lossy()) {
            left_out.push(from);
            continue;
        }
        let copied = entry.file_type().and_then(|ft| {
            if ft.is_symlink() {
                #[cfg(unix)]
                std::os::unix::fs::symlink(fs::read_link(&from)?, &to)?;
                Ok(())
            } else if ft.is_dir() {
                copy_tree_leaving_out(&from, &to, skipped, leave_out, left_out)
            } else if ft.is_file() {
                clone_file(&from, &to)
            } else {
                Ok(())
            }
        });
        match copied {
            Err(e) if passable(&e) => {
                let _ = fs::remove_file(&to);
                skipped.push(from);
            }
            other => other?,
        }
    }
    Ok(())
}

/// A number of seconds from a setting; one too large to hold counts as very long.
pub fn seconds(value: f64) -> Duration {
    Duration::try_from_secs_f64(value.max(0.0)).unwrap_or(Duration::MAX)
}

/// Move a file or folder, falling back to copy + delete across volumes.
pub fn move_path(src: &Path, dst: &Path) -> io::Result<()> {
    if let Some(parent) = dst.parent() {
        create_private_dir_all(parent)?;
    }
    match fs::rename(src, dst) {
        Ok(()) => Ok(()),
        Err(e) if is_cross_device(&e) => {
            let md = fs::symlink_metadata(src)?;
            if md.is_dir() {
                copy_tree(src, dst)?;
                fs::remove_dir_all(src)
            } else {
                clone_file(src, dst)?;
                fs::remove_file(src)
            }
        }
        Err(e) => Err(e),
    }
}

fn is_cross_device(e: &io::Error) -> bool {
    #[cfg(unix)]
    return e.raw_os_error() == Some(libc::EXDEV);
    #[cfg(windows)]
    return e.raw_os_error() == Some(17); // ERROR_NOT_SAME_DEVICE
    #[allow(unreachable_code)]
    false
}

/// A path that does not exist yet: `base`, `base.1`, `base.2`, …
pub fn unique_path(base: PathBuf) -> PathBuf {
    if fs::symlink_metadata(&base).is_err() {
        return base;
    }
    for n in 1.. {
        let mut s = base.clone().into_os_string();
        s.push(format!(".{n}"));
        let candidate = PathBuf::from(s);
        if fs::symlink_metadata(&candidate).is_err() {
            return candidate;
        }
    }
    unreachable!()
}

#[cfg(test)]
mod own_link_tests {
    use super::own_link_target as own_link_target_in;
    use std::fs;
    use std::os::unix::fs::symlink;

    #[test]
    fn a_moved_transcript_is_followed_and_nothing_else_is() {
        const A: &str = "aaaaaaaa-0000-4000-8000-000000000001";
        const B: &str = "bbbbbbbb-0000-4000-8000-000000000002";
        const C: &str = "cccccccc-0000-4000-8000-000000000003";
        let tmp = tempfile::tempdir().unwrap();
        let home = tmp.path().join("home");
        let projects = home.join(".claude/projects/-work-new");
        let kept = home.join("work/.claude/sessions/-work");
        fs::create_dir_all(&projects).unwrap();
        fs::create_dir_all(&kept).unwrap();
        fs::write(kept.join(format!("{A}.jsonl")), "{}\n").unwrap();
        fs::create_dir_all(kept.join(A)).unwrap();
        fs::write(home.join("secret"), "x").unwrap();
        fs::write(home.join(format!("{B}.txt")), "x").unwrap();
        let outside = tmp.path().join("outside");
        fs::create_dir_all(&outside).unwrap();
        fs::write(outside.join(format!("{C}.jsonl")), "{}\n").unwrap();

        let link = |name: &str, to: &std::path::Path| {
            let at = projects.join(name);
            symlink(to, &at).unwrap();
            at
        };
        // Under another folder name than the file's: the session's folder changed after it moved.
        let file = link(&format!("{A}.jsonl"), &kept.join(format!("{A}.jsonl")));
        let dir = link(A, &kept.join(A));
        let renamed = link(&format!("{B}.jsonl"), &kept.join(format!("{A}.jsonl")));
        let secret = link("secret", &home.join("secret"));
        let not_a_transcript = link(&format!("{B}.txt"), &home.join(format!("{B}.txt")));
        let out = link(&format!("{C}.jsonl"), &outside.join(format!("{C}.jsonl")));

        let real = fs::canonicalize(kept.join(format!("{A}.jsonl"))).unwrap();
        assert_eq!(own_link_target_in(&file, false, &home), Some(real));
        assert!(own_link_target_in(&dir, true, &home).is_some());
        assert_eq!(own_link_target_in(&dir, false, &home), None, "a folder is not a transcript");
        assert_eq!(own_link_target_in(&file, true, &home), None, "a transcript is not a folder");
        assert_eq!(own_link_target_in(&renamed, false, &home), None, "another session's name");
        assert_eq!(own_link_target_in(&secret, false, &home), None, "not a session's name, though the same");
        assert_eq!(own_link_target_in(&not_a_transcript, false, &home), None, "not a transcript");
        assert_eq!(own_link_target_in(&out, false, &home), None, "outside the home folder");
        assert_eq!(own_link_target_in(&kept.join(format!("{A}.jsonl")), false, &home), None, "a plain file is not a link");
    }
}
