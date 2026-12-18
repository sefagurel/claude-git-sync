//! Is Claude Desktop running, and which account has it loaded?
//!
//! Desktop writes only the loaded account's index and reads it only when that account
//! loads, so this decides what we may touch. Signals, most exact first:
//! * `main.log`: `[LocalSessionManager] Initialization succeeded — accountId=…, orgId=…`
//! * `config.json`: `lastKnownAccountUuid`
//!
//! When Desktop runs but neither signal is readable, every index counts as loaded.
//!
//! What we tell people is open is narrower: the account Desktop signed in to last, with the
//! organization from the log only when the newest line is about that account.

use crate::ctx::{Ctx, LogScan};
use crate::fsx;
use crate::model::{is_uuid, AppState};
use serde_json::Value;
use std::collections::BTreeSet;
use std::fs;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

const INIT_MARKER: &str = "[LocalSessionManager] Initialization succeeded";
/// How much of a log to read the first time: all of it, as Desktop starts a new `main.log` at
/// about 10 MB. A shorter tail can miss the line of the account in use after a few days, and
/// fall back to an older file's line about another account.
const TAIL_BYTES: u64 = 12 * 1024 * 1024;

pub fn detect(ctx: &Ctx) -> AppState {
    let running = is_running(ctx);
    let mut accounts = BTreeSet::new();
    let mut pairs = BTreeSet::new();
    let mut sources = Vec::new();
    // What Desktop shows, for telling people: an account, and its organization when known.
    let mut open: Option<(String, Option<String>)> = None;
    if let Some(active) = &ctx.fake.active {
        for item in active {
            let (acct, org) = match item.split_once('/') {
                Some((a, o)) => (a.to_string(), Some(o.to_string())),
                None => (item.clone(), None),
            };
            if let Some(org) = &org {
                pairs.insert((acct.clone(), org.clone()));
            }
            accounts.insert(acct.clone());
            open.get_or_insert((acct, org));
        }
        sources.push("override");
    }
    let mut init_marker = None;
    let mut init_at = None;
    if ctx.fake.active.is_none() {
        if let Some(acct) = last_known_account(ctx) {
            accounts.insert(acct.clone());
            open = Some((acct, None));
            sources.push("config.json");
        }
    }
    if let Some(init) = last_init(ctx) {
        init_marker = Some(init.marker);
        init_at = init.at;
        if ctx.fake.active.is_none() {
            // The newest line can predate the last sign-in (it may sit in an older log file), so
            // it only names the organization of the account signed in to.
            match &mut open {
                Some((acct, org)) if *acct == init.acct => *org = Some(init.org.clone()),
                Some(_) => {}
                None => open = Some((init.acct.clone(), Some(init.org.clone()))),
            }
            accounts.insert(init.acct.clone());
            pairs.insert((init.acct, init.org));
            sources.push("Desktop log");
        }
    }
    let (open_account, open_org) = match open.filter(|_| running) {
        Some((acct, org)) => (Some(acct), org),
        None => (None, None),
    };
    // Keep a just-left account read-only for a moment: Desktop flushes it after switching.
    let grace = fsx::seconds(ctx.config().switch_grace_seconds);
    let mut recent = ctx.caches.recent_accounts.lock().unwrap();
    if running {
        for a in &accounts {
            recent.insert(a.clone(), Instant::now());
        }
    }
    recent.retain(|_, t| t.elapsed() <= grace);
    accounts.extend(recent.keys().cloned());
    // A run that lasts a moment has not seen the account Claude just left. When Claude loaded one
    // only just now, it may still be saving the other: hands off everything for that moment.
    let just_loaded = running && init_at.is_some_and(|at| (fsx::now_secs() - at).abs() < grace.as_secs_f64());
    AppState {
        running,
        uncertain: accounts.is_empty() || just_loaded,
        accounts,
        pairs,
        source: if sources.is_empty() { "unknown".into() } else { sources.join(" + ") },
        init_marker,
        open_account,
        open_org,
    }
}

pub fn is_running(ctx: &Ctx) -> bool {
    if let Some(r) = ctx.fake.running {
        return r;
    }
    // If the process table cannot be read, assume Desktop runs: the safe side.
    process::desktop_running().unwrap_or(true)
}

/// Whether Claude and all its helpers are gone.
pub fn closed(ctx: &Ctx) -> bool {
    match ctx.fake.running {
        Some(running) => !running,
        None => !process::any_running(),
    }
}

/// Why a change to Claude's sign-in cannot be made now.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NotReady {
    /// Claude or one of its helpers runs. Closing it is up to the app.
    StillOpen,
    /// Claude's updater is replacing the app.
    Updating,
}

impl std::fmt::Display for NotReady {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            NotReady::StillOpen => "quit Claude first, then try again",
            NotReady::Updating => "Claude is updating; try again in a minute",
        })
    }
}

impl std::error::Error for NotReady {}

/// Refuse while Claude runs. Once it has quit its helpers get up to `helpers` to go too.
pub fn require_closed(ctx: &Ctx, helpers: Duration) -> anyhow::Result<()> {
    if is_running(ctx) {
        return Err(NotReady::StillOpen.into());
    }
    let deadline = Instant::now() + helpers;
    while !closed(ctx) {
        if Instant::now() >= deadline {
            return Err(NotReady::StillOpen.into());
        }
        std::thread::sleep(Duration::from_millis(250));
    }
    Ok(())
}

/// Wait up to `timeout` while Claude's updater replaces the app: changing its data in the middle
/// of that leaves it broken.
pub fn wait_for_update(ctx: &Ctx, timeout: Duration) -> anyhow::Result<()> {
    if ctx.fake.running.is_some() {
        return Ok(());
    }
    let deadline = Instant::now() + timeout;
    while process::updating() {
        if Instant::now() >= deadline {
            return Err(NotReady::Updating.into());
        }
        std::thread::sleep(Duration::from_millis(500));
    }
    Ok(())
}

pub fn last_known_account(ctx: &Ctx) -> Option<String> {
    let Ok(Value::Object(cfg)) = fsx::read_json(&ctx.paths.desktop_config(), 16 * 1024 * 1024) else {
        return None;
    };
    cfg.get("lastKnownAccountUuid").and_then(Value::as_str).filter(|s| is_uuid(s)).map(str::to_string)
}

/// The newest "Initialization succeeded" line in Desktop's log.
pub struct InitLine {
    pub acct: String,
    pub org: String,
    /// `<log file name>@<byte offset>`: changes whenever Desktop loads a session list again.
    pub marker: String,
    /// When Desktop wrote it (Unix seconds), when its timestamp can be read.
    pub at: Option<f64>,
}

pub fn last_init(ctx: &Ctx) -> Option<InitLine> {
    let mut files: Vec<(std::time::SystemTime, PathBuf)> = fs::read_dir(&ctx.paths.desktop_logs)
        .ok()?
        .flatten()
        .filter(|e| {
            let n = e.file_name().to_string_lossy().into_owned();
            n.starts_with("main") && n.ends_with(".log")
        })
        .filter_map(|e| Some((e.metadata().ok()?.modified().ok()?, e.path())))
        .collect();
    files.sort_by_key(|f| std::cmp::Reverse(f.0));
    let mut scans = ctx.caches.log_scan.lock().unwrap();
    for (_, path) in files.into_iter().take(4) {
        let scan = scans.entry(path.clone()).or_default();
        if let Some((acct, org)) = scan_log(&path, scan) {
            let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
            return Some(InitLine { acct, org, marker: format!("{name}@{}", scan.found_at), at: scan.found_time });
        }
    }
    None
}

fn find_all(hay: &[u8], needle: &[u8]) -> Vec<usize> {
    let mut out = Vec::new();
    let mut i = 0;
    while i + needle.len() <= hay.len() {
        if hay[i] == needle[0] && &hay[i..i + needle.len()] == needle {
            out.push(i);
            i += needle.len();
        } else {
            i += 1;
        }
    }
    out
}

/// Re-read only what was appended since the last call (with some overlap).
fn scan_log(path: &Path, scan: &mut LogScan) -> Option<(String, String)> {
    let len = fs::metadata(path).ok()?.len();
    if len < scan.offset {
        *scan = LogScan::default(); // rotated or truncated
    }
    if scan.offset == 0 {
        scan.offset = len.saturating_sub(TAIL_BYTES);
    }
    let start = scan.offset.saturating_sub(512);
    let mut f = fs::File::open(path).ok()?;
    f.seek(SeekFrom::Start(start)).ok()?;
    let mut buf = Vec::new();
    f.take(len - start).read_to_end(&mut buf).ok()?;
    let needle = INIT_MARKER.as_bytes();
    for idx in find_all(&buf, needle) {
        let from = idx + needle.len();
        let tail = String::from_utf8_lossy(&buf[from..buf.len().min(from + 200)]);
        if let (Some(acct), Some(org)) = (value_after(&tail, "accountId="), value_after(&tail, "orgId=")) {
            scan.found = Some((acct, org));
            scan.found_at = start + idx as u64;
            let line = buf[..idx].iter().rposition(|b| *b == b'\n').map_or(0, |n| n + 1);
            scan.found_time = line_time(&buf[line..idx]);
        }
    }
    scan.offset = start + buf.len() as u64;
    scan.found.clone()
}

/// The local time a log line starts with, as electron-log writes it (`2026-09-30 11:57:01 …`,
/// or `[2026-09-30 11:57:01.123] …`), in Unix seconds.
pub(crate) fn line_time(line: &[u8]) -> Option<f64> {
    use chrono::{Local, NaiveDateTime, TimeZone as _};
    let text = String::from_utf8_lossy(line.get(..24.min(line.len()))?);
    let text = text.trim_start_matches('[');
    let stamp = NaiveDateTime::parse_from_str(text.get(..19)?, "%Y-%m-%d %H:%M:%S").ok()?;
    Local.from_local_datetime(&stamp).earliest().map(|t| t.timestamp() as f64)
}

fn value_after(text: &str, key: &str) -> Option<String> {
    let at = text.find(key)? + key.len();
    let v = text.get(at..at + 36)?;
    is_uuid(v).then(|| v.to_string())
}

/// Whether Claude's updater is replacing the app: starting Claude in the middle of that breaks it.
pub fn updating() -> bool {
    process::updating()
}

mod process {
    //! A tiny process-table reader per platform, just enough to spot Claude Desktop.

    /// Claude Desktop's main executable.
    #[cfg(target_os = "macos")]
    const MAIN: &[u8] = b"Claude.app/Contents/MacOS/Claude";

    /// Claude's own helpers: the network service and the page renderers, which hold its cookies and
    /// site storage open. Other programs in the app (the crash reporter, what its sessions start)
    /// never touch those, and can outlive it.
    #[cfg(target_os = "macos")]
    const HELPERS: &[u8] = b"Claude.app/Contents/Frameworks/Claude Helper";
    /// Squirrel's installer, which replaces the app during an update.
    #[cfg(target_os = "macos")]
    const UPDATER: &[u8] = b"Claude.app/Contents/Frameworks/Squirrel.framework/Resources/ShipIt";

    #[cfg(target_os = "macos")]
    pub fn updating() -> bool {
        pids(|p| p.ends_with(UPDATER)).is_some_and(|found| !found.is_empty())
    }

    /// Claude or one of its helpers. If the table cannot be read, yes: the safe side.
    #[cfg(target_os = "macos")]
    pub fn any_running() -> bool {
        let holds_sign_in = |p: &[u8]| p.ends_with(MAIN) || p.windows(HELPERS.len()).any(|w| w == HELPERS);
        pids(holds_sign_in).is_none_or(|found| !found.is_empty())
    }

    #[cfg(not(target_os = "macos"))]
    pub fn updating() -> bool {
        false
    }

    #[cfg(not(target_os = "macos"))]
    pub fn any_running() -> bool {
        desktop_running().unwrap_or(true)
    }

    /// Process ids whose executable path `matches`; `None` when the table cannot be read.
    #[cfg(target_os = "macos")]
    fn pids(matches: impl Fn(&[u8]) -> bool) -> Option<Vec<i32>> {
        let count = unsafe { libc::proc_listallpids(std::ptr::null_mut(), 0) };
        if count <= 0 {
            return None;
        }
        let mut pids = vec![0i32; count as usize + 256];
        let size = (pids.len() * std::mem::size_of::<i32>()) as i32;
        let count = unsafe { libc::proc_listallpids(pids.as_mut_ptr().cast(), size) };
        if count <= 0 {
            return None;
        }
        let mut path = vec![0u8; libc::PROC_PIDPATHINFO_MAXSIZE as usize];
        let mut found = Vec::new();
        for &pid in pids.iter().take(count as usize) {
            if pid <= 0 {
                continue;
            }
            let n = unsafe { libc::proc_pidpath(pid, path.as_mut_ptr().cast(), path.len() as u32) };
            if n > 0 && matches(&path[..n as usize]) {
                found.push(pid);
            }
        }
        Some(found)
    }

    #[cfg(target_os = "macos")]
    pub fn desktop_running() -> Option<bool> {
        pids(|p| p.ends_with(MAIN)).map(|found| !found.is_empty())
    }

    #[cfg(target_os = "linux")]
    pub fn desktop_running() -> Option<bool> {
        // Linux builds are unofficial (e.g. claude-desktop-debian): an Electron process whose
        // executable or command line names claude-desktop. The Claude Code CLI ("claude") is
        // deliberately not matched.
        let entries = std::fs::read_dir("/proc").ok()?;
        for e in entries.flatten() {
            let name = e.file_name();
            let Some(pid) = name.to_str().filter(|s| s.bytes().all(|b| b.is_ascii_digit())) else { continue };
            let comm = std::fs::read_to_string(format!("/proc/{pid}/comm")).unwrap_or_default();
            let comm = comm.trim();
            if comm == "claude-desktop" || comm == "Claude" {
                return Some(true);
            }
            if comm == "electron" || comm.starts_with("claude") {
                let cmd = std::fs::read(format!("/proc/{pid}/cmdline")).unwrap_or_default();
                if String::from_utf8_lossy(&cmd).contains("claude-desktop") {
                    return Some(true);
                }
            }
        }
        Some(false)
    }

    #[cfg(windows)]
    pub fn desktop_running() -> Option<bool> {
        use windows_sys::Win32::Foundation::{CloseHandle, INVALID_HANDLE_VALUE};
        use windows_sys::Win32::System::Diagnostics::ToolHelp::{
            CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W, TH32CS_SNAPPROCESS,
        };
        use windows_sys::Win32::System::Threading::{
            OpenProcess, QueryFullProcessImageNameW, PROCESS_QUERY_LIMITED_INFORMATION,
        };

        unsafe {
            let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
            if snap == INVALID_HANDLE_VALUE {
                return None;
            }
            let mut entry: PROCESSENTRY32W = std::mem::zeroed();
            entry.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
            let mut found = false;
            let mut ok = Process32FirstW(snap, &mut entry) != 0;
            while ok {
                let len = entry.szExeFile.iter().position(|c| *c == 0).unwrap_or(entry.szExeFile.len());
                let exe = String::from_utf16_lossy(&entry.szExeFile[..len]);
                if exe.eq_ignore_ascii_case("claude.exe") {
                    let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, 0, entry.th32ProcessID);
                    if !handle.is_null() {
                        let mut buf = [0u16; 1024];
                        let mut size = buf.len() as u32;
                        if QueryFullProcessImageNameW(handle, 0, buf.as_mut_ptr(), &mut size) != 0 {
                            let path = String::from_utf16_lossy(&buf[..size as usize]).to_lowercase();
                            // Desktop lives in ...\AnthropicClaude\app-<version>\ or a Store
                            // package; the Claude Code CLI (also claude.exe) does not.
                            if path.contains("anthropicclaude")
                                || path.contains("\\windowsapps\\claude")
                                || path.contains("\\app-")
                            {
                                found = true;
                            }
                        }
                        CloseHandle(handle);
                    }
                }
                if found {
                    break;
                }
                ok = Process32NextW(snap, &mut entry) != 0;
            }
            CloseHandle(snap);
            Some(found)
        }
    }

    #[cfg(not(any(target_os = "macos", target_os = "linux", windows)))]
    pub fn desktop_running() -> Option<bool> {
        None
    }
}
