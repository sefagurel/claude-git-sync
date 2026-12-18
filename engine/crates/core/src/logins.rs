//! Switching the account Claude Desktop is signed in to.
//!
//! Desktop keeps one sign-in: the claude.ai web session (its cookies and the site's storage) and
//! the tokens it caches in `config.json`, all encrypted with a key in this Mac's login keychain.
//! To switch, the sign-in in use is set aside in `<state>/logins/<account>` and the target's is put
//! back where it was. The files move as they are: nothing is decrypted, read, refreshed or sent
//! anywhere. Nobody signs out either, since that ends a sign-in on the server for good.
//!
//! This tool never closes or starts Claude; the desktop app does both. A switch is refused while
//! Claude or one of its helpers runs.
//!
//! Tokens rotate while Claude runs, so a sign-in is set aside afresh every time it is left, and
//! a copy is never put back twice. A sign-in left unused for about four weeks expires; Claude
//! then opens on its sign-in page, and signing in there again makes the account switchable again.
//!
//! Every move is written to a journal first: a switch that fails is undone, and one that was
//! interrupted (a crash, a power cut) is undone or finished the next time anyone looks. No sign-in
//! is deleted here: what gets replaced or left over goes to the trash, emptied after 30 days.

use crate::apply::Lock;
use crate::config::State;
use crate::ctx::Ctx;
use crate::desktop;
use crate::fsx;
use crate::model::is_uuid;
use crate::paths::Paths;
use crate::snapshot;
use anyhow::{Context as _, Result};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// Desktop's sign-in in its data folder: the web session and the site's storage.
const ITEMS: &[&str] = &["Cookies", "Cookies-journal", "Local Storage", "Session Storage", "IndexedDB", "WebStorage"];
/// The keys of Desktop's `config.json` that belong to the sign-in.
const KEYS: &[&str] = &["oauth:tokenCache", "oauth:tokenCacheV2", "lastKnownAccountUuid"];
/// State Desktop keeps for the signed-in account and makes again: set aside with it on a switch,
/// and not put back.
const DROP: &[&str] = &["bridge-state.json"];

/// In a saved sign-in's folder: its keys from Desktop's `config.json`, and what we know of it.
const KEYS_FILE: &str = "config.json";
const ABOUT_FILE: &str = "about.json";
const JOURNAL: &str = "switch.json";
const CONFIG_BEFORE: &str = ".config-before.json";

/// How long Claude's helpers get to go once Claude itself has quit, and its updater to finish.
const HELPERS_TIMEOUT: Duration = Duration::from_secs(30);
const UPDATE_TIMEOUT: Duration = Duration::from_secs(180);

/// A sign-in unused for this long has probably expired on the server.
pub const EXPIRES_AFTER_DAYS: f64 = 28.0;

/// Whether switching is available on this system: macOS for now.
pub fn supported() -> bool {
    cfg!(target_os = "macos")
}

/// A sign-in set aside, ready to switch to.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Saved {
    /// The account's UUID.
    pub account: String,
    pub email: Option<String>,
    /// When it was set aside (Unix seconds): when it was last in use.
    pub set_aside_at: f64,
}

impl Saved {
    /// Whether it has probably expired: set aside for about four weeks.
    pub fn stale(&self) -> bool {
        fsx::now_secs() - self.set_aside_at > EXPIRES_AFTER_DAYS * 86_400.0
    }
}

/// Who Claude is signed in to, and who it can switch to.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Logins {
    pub supported: bool,
    /// The account Claude is signed in to.
    pub signed_in: Option<String>,
    /// Sign-ins set aside, other than the one in use.
    pub saved: Vec<Saved>,
    /// A switch was interrupted; it is undone or finished once Claude is closed.
    pub interrupted: bool,
}

impl Logins {
    pub fn saved(&self, account: &str) -> Option<&Saved> {
        self.saved.iter().find(|s| s.account == account)
    }
}

pub fn list(ctx: &Ctx) -> Logins {
    let signed_in = desktop::last_known_account(ctx);
    let mut saved: Vec<Saved> = fs::read_dir(root(&ctx.paths))
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| {
            let account = e.file_name().to_string_lossy().into_owned();
            is_saved(&ctx.paths, &account).then(|| about(&e.path(), account))
        })
        .filter(|s| Some(&s.account) != signed_in.as_ref())
        .collect();
    saved.sort_by(|a, b| b.set_aside_at.total_cmp(&a.set_aside_at));
    let interrupted = fs::symlink_metadata(root(&ctx.paths).join(JOURNAL)).is_ok();
    Logins { supported: supported(), signed_in, saved, interrupted }
}

/// Who Claude should be signed in to after a switch.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Target<'a> {
    Account(&'a str),
    /// Nobody: Claude opens on its sign-in page, to sign in to another account.
    SignedOut,
}

/// Why a switch was not even tried.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Refused {
    Unsupported,
    /// There is no sign-in saved for that account.
    NothingSaved,
    /// The journal of an interrupted switch names files that are none of ours. Nothing was moved,
    /// and it was set aside.
    BadJournal,
}

impl std::fmt::Display for Refused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Refused::Unsupported => "switching accounts is not supported on this system yet",
            Refused::NothingSaved => "no sign-in is saved for that account; sign in to it once in Claude",
            Refused::BadJournal => "the record of an interrupted switch names unexpected files, so it was set aside",
        })
    }
}

impl std::error::Error for Refused {}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Switched {
    /// The account set aside, when Claude was signed in.
    pub from: Option<String>,
    pub to: Option<String>,
}

/// Set Claude's sign-in aside and put `target`'s back. Claude must be closed: starting it again is
/// up to whoever asked.
pub fn switch(ctx: &Ctx, target: Target) -> Result<Switched> {
    // A stand-in Desktop (tests, scripts) works everywhere.
    if !supported() && ctx.fake.running.is_none() {
        return Err(Refused::Unsupported.into());
    }
    let to = match target {
        Target::Account(account) if is_uuid(account) => Some(account.to_string()),
        // An account names a folder here, so anything else stops at the door.
        Target::Account(_) => return Err(Refused::NothingSaved.into()),
        Target::SignedOut => None,
    };
    let _lock = Lock::acquire(ctx, Duration::from_secs(30))?;
    if let Some(account) = &to {
        if !is_saved(&ctx.paths, account) && desktop::last_known_account(ctx).as_ref() != Some(account) {
            return Err(Refused::NothingSaved.into());
        }
    }
    desktop::require_closed(ctx, HELPERS_TIMEOUT)?;
    desktop::wait_for_update(ctx, UPDATE_TIMEOUT)?;
    // The updater starts Claude again once it is done.
    desktop::require_closed(ctx, HELPERS_TIMEOUT)?;
    recover(&ctx.paths)?;
    let from = desktop::last_known_account(ctx);
    if from.is_some() && from == to {
        // Already signed in to it; a copy set aside earlier is out of date.
        if let Some(account) = &to {
            to_trash(&ctx.paths, &saved_dir(&ctx.paths, account), account)?;
        }
    } else {
        // Nothing on disk may name this account any more, but the list remembers.
        let email = from.as_ref().and_then(|a| {
            crate::scan::account_labels(ctx)
                .remove(a)
                .or_else(|| crate::accounts::Roster::load(&ctx.paths).slot(a).and_then(|s| s.email.clone()))
        });
        swap(ctx, from.as_deref(), to.as_deref(), email)?;
    }
    snapshot::prune(ctx, &State::load(&ctx.paths));
    Ok(Switched { from, to })
}

/// Put the sign-in saved for `account` in the trash.
pub fn forget(ctx: &Ctx, account: &str) -> Result<()> {
    if !is_uuid(account) {
        return Err(Refused::NothingSaved.into());
    }
    let _lock = Lock::acquire(ctx, Duration::from_secs(30))?;
    to_trash(&ctx.paths, &saved_dir(&ctx.paths, account), account)?;
    snapshot::prune(ctx, &State::load(&ctx.paths));
    Ok(())
}

fn root(paths: &Paths) -> PathBuf {
    paths.state_dir.join("logins")
}

fn saved_dir(paths: &Paths, account: &str) -> PathBuf {
    root(paths).join(account)
}

/// A real folder, not a link: what is in it gets moved into Claude's data folder.
fn is_saved(paths: &Paths, account: &str) -> bool {
    let dir = saved_dir(paths, account);
    is_uuid(account) && fs::symlink_metadata(&dir).is_ok_and(|md| md.is_dir()) && dir.join(KEYS_FILE).is_file()
}

fn about(dir: &Path, account: String) -> Saved {
    let saved = fsx::read_json(&dir.join(ABOUT_FILE), 64 * 1024).ok().and_then(|v| serde_json::from_value(v).ok());
    Saved { account, ..saved.unwrap_or_default() }
}

/// Move `what` to the trash as `<stamp>/logins/<name>`, where it stays private until it is emptied.
fn to_trash(paths: &Paths, what: &Path, name: &str) -> Result<()> {
    if fs::symlink_metadata(what).is_err() {
        return Ok(());
    }
    fsx::make_private_dir(&paths.trash_dir())?;
    let target = fsx::unique_path(paths.trash_dir().join(snapshot::stamp()).join("logins").join(name));
    fsx::move_path(what, &target).with_context(|| format!("moving {} to the trash", what.display()))?;
    Ok(())
}

// ------------------------------------------------------------------------ the swap

/// A switch in progress, kept on disk so it can be undone or finished after an interruption.
#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Journal {
    from: Option<String>,
    to: Option<String>,
    /// Where the outgoing sign-in gathers before it is filed.
    stage: PathBuf,
    /// Moves noted so far, in order. The last one may not have happened.
    moves: Vec<(PathBuf, PathBuf)>,
    /// Desktop's `config.json` as it was, kept to put back (none when there was none).
    config_before: Option<PathBuf>,
    /// The checksum of what this switch writes there. Noted first, as the last step before the
    /// switch counts as made: anything else found there later is someone else's doing.
    config_written: Option<u64>,
    /// Going back has begun, and goes on to the end whatever is found next.
    undoing: bool,
    /// While undoing, a piece turned out to have been replaced meanwhile.
    stranded: bool,
    /// Everything is in place; only filing the outgoing sign-in and tidying up are left.
    committed: bool,
    #[serde(skip)]
    path: PathBuf,
}

impl Journal {
    fn save(&self) -> Result<()> {
        let body = serde_json::to_vec_pretty(self)?;
        fsx::atomic_write(&self.path, &body, None, false)?;
        Ok(())
    }

    /// Noted before it is made: after a crash a move noted but not made is skipped, while one made
    /// but not noted would leave a sign-in nobody looks for.
    fn moved(&mut self, from: PathBuf, to: PathBuf) -> Result<()> {
        self.moves.push((from.clone(), to.clone()));
        self.save()?;
        fsx::move_path(&from, &to).with_context(|| format!("moving {} to {}", from.display(), to.display()))?;
        Ok(())
    }

    /// Whether everything it names is where a switch would have put it. It decides what gets
    /// moved, so a file that says otherwise is not followed.
    fn is_ours(&self, paths: &Paths) -> bool {
        let root = root(paths);
        let account_fine = |account: &Option<String>| account.as_deref().is_none_or(is_uuid);
        let stage_fine = self.stage.parent() == Some(root.as_path())
            && self
                .stage
                .file_name()
                .and_then(|n| n.to_str())
                .is_some_and(|n| n.starts_with('.') && n.ends_with(".incoming"));
        let end_fine = |path: &Path| {
            let Some(name) = path.file_name().and_then(|n| n.to_str()) else { return false };
            let Some(dir) = path.parent() else { return false };
            (ITEMS.contains(&name) || DROP.contains(&name))
                && (dir == paths.user_data
                    || dir == self.stage
                    || (dir.parent() == Some(root.as_path())
                        && dir.file_name().and_then(|n| n.to_str()).is_some_and(is_uuid)))
        };
        account_fine(&self.from)
            && account_fine(&self.to)
            && stage_fine
            && self.moves.iter().all(|(from, to)| end_fine(from) && end_fine(to))
            && self.config_before.as_ref().is_none_or(|before| *before == root.join(CONFIG_BEFORE))
    }

    /// Everything was in place when the switch stopped, and Claude has run on it since: its tokens
    /// are the newest there are, so the switch stands.
    fn claude_ran_on_it(&self, paths: &Paths) -> bool {
        let Some(written) = self.config_written else { return false };
        let Ok(now) = fs::read(paths.desktop_config()) else { return false };
        let before = self.config_before.as_ref().and_then(|b| fs::read(b).ok());
        checksum(&now) != written && before.as_deref() != Some(now.as_slice())
    }

    /// Put every move back, newest first, and Desktop's `config.json` as it was. A move leaves the
    /// journal once it is back, so that this can stop anywhere and start again.
    ///
    /// A piece whose place was taken meanwhile (Claude ran after an interrupted switch and made a
    /// new one) is never deleted: what was set aside is filed as the account's saved sign-in.
    fn undo(&mut self, paths: &Paths) -> Result<()> {
        self.undoing = true;
        self.save()?;
        while let Some((from, to)) = self.moves.last().cloned() {
            if fs::symlink_metadata(&to).is_ok() {
                if fs::symlink_metadata(&from).is_err() {
                    fsx::move_path(&to, &from).with_context(|| format!("moving {} back", to.display()))?;
                } else {
                    self.stranded = true;
                }
            }
            self.moves.pop();
            self.save()?;
        }
        let before = self.config_before.as_ref().filter(|b| b.is_file());
        if self.stranded {
            self.keep_stranded(paths, before)?;
        } else {
            self.restore_config(paths, before)?;
        }
        self.tidy(paths);
        Ok(())
    }

    /// Put Desktop's `config.json` back if what is there is what this switch wrote. Anything else
    /// is either as it was, or Claude's own and newer.
    fn restore_config(&self, paths: &Paths, before: Option<&PathBuf>) -> Result<()> {
        let path = paths.desktop_config();
        let ours = self.config_written.is_some_and(|w| fs::read(&path).is_ok_and(|now| checksum(&now) == w));
        if !ours {
            return Ok(());
        }
        match before {
            Some(before) => {
                let body = fs::read(before).context("reading the copy of Claude's config.json")?;
                fsx::atomic_write(&path, &body, None, false).context("restoring Claude's config.json")?;
            }
            None => fs::remove_file(&path).context("removing Claude's config.json")?,
        }
        Ok(())
    }

    /// File a sign-in that could not be put back under its account, keys included, or send it to
    /// the trash when that account has one saved already.
    fn keep_stranded(&self, paths: &Paths, config_before: Option<&PathBuf>) -> Result<()> {
        fsx::create_private_dir_all(&self.stage)?;
        let keys = self.stage.join(KEYS_FILE);
        if !keys.exists() {
            if let Some(Value::Object(config)) = config_before.and_then(|b| fsx::read_json(b, 16 * 1024 * 1024).ok()) {
                let saved: Map<String, Value> =
                    KEYS.iter().filter_map(|k| config.get(*k).map(|v| (k.to_string(), v.clone()))).collect();
                fsx::atomic_write(&keys, &serde_json::to_vec_pretty(&saved)?, None, false)?;
            }
        }
        match self.from.as_ref().filter(|account| !saved_dir(paths, account).exists()) {
            Some(account) => {
                let about = Saved { account: account.clone(), email: None, set_aside_at: fsx::now_secs() };
                fsx::atomic_write(&self.stage.join(ABOUT_FILE), &serde_json::to_vec_pretty(&about)?, None, false)?;
                let home = saved_dir(paths, account);
                fs::rename(&self.stage, &home).with_context(|| format!("keeping {}", self.stage.display()))?;
            }
            None => to_trash(paths, &self.stage, "stranded")?,
        }
        Ok(())
    }

    /// File the outgoing sign-in under its account, and send what it replaces and what is left of
    /// the one now in use to the trash.
    fn finish(&self, paths: &Paths, email: Option<String>) -> Result<()> {
        match &self.from {
            Some(account) if self.stage.exists() => {
                let about = Saved { account: account.clone(), email, set_aside_at: fsx::now_secs() };
                fsx::atomic_write(&self.stage.join(ABOUT_FILE), &serde_json::to_vec_pretty(&about)?, None, false)?;
                let dir = saved_dir(paths, account);
                to_trash(paths, &dir, account)?;
                fs::rename(&self.stage, &dir).with_context(|| format!("filing {}", dir.display()))?;
            }
            Some(_) => {}
            // Claude did not say whose it was, and it may still be someone's sign-in.
            None => to_trash(paths, &self.stage, "unknown")?,
        }
        if let Some(account) = &self.to {
            to_trash(paths, &saved_dir(paths, account), account)?;
        }
        self.tidy(paths);
        Ok(())
    }

    fn tidy(&self, paths: &Paths) {
        if let Some(before) = &self.config_before {
            let _ = fs::remove_file(before);
        }
        if !self.committed {
            // After an undo only the copy of the keys should be left: anything else is kept.
            let _ = fs::remove_file(self.stage.join(KEYS_FILE));
            if fs::remove_dir(&self.stage).is_err() {
                let _ = to_trash(paths, &self.stage, "stranded");
            }
        }
        let _ = fs::remove_file(&self.path);
    }
}

/// FNV-1a: enough to tell whether a file is still what was written, and stable across versions.
fn checksum(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0xcbf2_9ce4_8422_2325, |hash, b| (hash ^ u64::from(*b)).wrapping_mul(0x0000_0100_0000_01b3))
}

/// Set `from`'s sign-in aside and put `to`'s in its place (nobody's, for `None`), all or nothing.
fn swap(ctx: &Ctx, from: Option<&str>, to: Option<&str>, email: Option<String>) -> Result<()> {
    let paths = &ctx.paths;
    let root = root(paths);
    fsx::make_private_dir(&root)?;
    let stage = root.join(format!(".{}.incoming", from.unwrap_or("unfinished")));
    // Something left by an older run: keep it, out of the way.
    to_trash(paths, &stage, "stranded")?;
    fsx::create_private_dir_all(&stage)?;
    let mut journal = Journal {
        from: from.map(str::to_string),
        to: to.map(str::to_string),
        stage: stage.clone(),
        path: root.join(JOURNAL),
        ..Journal::default()
    };
    journal.save()?;
    let result = (|| -> Result<()> {
        let config_path = paths.desktop_config();
        let before = match fs::read(&config_path) {
            Ok(bytes) => Some(bytes),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
            Err(e) => return Err(e).context("reading Claude's config.json"),
        };
        let mut config: Map<String, Value> = match &before {
            Some(bytes) => serde_json::from_slice(bytes).context("reading Claude's config.json")?,
            None => Map::new(),
        };
        if let Some(bytes) = &before {
            let copy = root.join(CONFIG_BEFORE);
            fsx::atomic_write(&copy, bytes, None, false)?;
            journal.config_before = Some(copy);
            journal.save()?;
        }
        // Set the sign-in in use aside.
        for name in ITEMS.iter().chain(DROP) {
            let live = paths.user_data.join(name);
            if fs::symlink_metadata(&live).is_ok() {
                journal.moved(live, stage.join(name))?;
            }
        }
        let keys: Map<String, Value> =
            KEYS.iter().filter_map(|k| config.get(*k).map(|v| (k.to_string(), v.clone()))).collect();
        fsx::atomic_write(&stage.join(KEYS_FILE), &serde_json::to_vec_pretty(&keys)?, None, false)?;
        // Put the target's back.
        for key in KEYS {
            config.remove(*key);
        }
        if let Some(account) = to {
            let saved = saved_dir(paths, account);
            anyhow::ensure!(is_saved(paths, account), Refused::NothingSaved);
            for name in ITEMS {
                let parked = saved.join(name);
                if fs::symlink_metadata(&parked).is_ok() {
                    journal.moved(parked, paths.user_data.join(name))?;
                }
            }
            let keys = fsx::read_json(&saved.join(KEYS_FILE), 16 * 1024 * 1024)?;
            if let Value::Object(keys) = keys {
                config.extend(keys);
            }
        }
        let body = desktop_json(&config)?;
        journal.config_written = Some(checksum(&body));
        journal.save()?;
        fsx::atomic_write(&config_path, &body, None, false)?;
        Ok(())
    })();
    if let Err(e) = result {
        journal.undo(paths).context("undoing the switch")?;
        return Err(e);
    }
    journal.committed = true;
    journal.save()?;
    // From here on the switch is made, whatever happens. Filing is finished the next time anyone looks.
    if let Err(e) = journal.finish(paths, email) {
        ctx.log(format!("filing the sign-in set aside: {e:#}"));
    }
    Ok(())
}

/// JSON the way Desktop writes its `config.json`: tab-indented, without a final newline.
fn desktop_json(config: &Map<String, Value>) -> Result<Vec<u8>> {
    use serde::Serialize as _;
    let mut out = Vec::new();
    let mut ser =
        serde_json::Serializer::with_formatter(&mut out, serde_json::ser::PrettyFormatter::with_indent(b"\t"));
    config.serialize(&mut ser)?;
    Ok(out)
}

/// `recover`, if Claude is not running and no other run is busy: for startup.
pub fn recover_if_idle(ctx: &Ctx) {
    if !desktop::closed(ctx) {
        return;
    }
    if let Ok(_lock) = Lock::acquire(ctx, Duration::ZERO) {
        if let Err(e) = recover(&ctx.paths) {
            ctx.log(format!("finishing an interrupted account switch: {e:#}"));
        }
    }
}

/// Undo a switch that was interrupted before everything was in place, or finish one that was
/// interrupted afterwards. Only while Claude is not running, which a switch makes sure of.
pub fn recover(paths: &Paths) -> Result<()> {
    let path = root(paths).join(JOURNAL);
    if fs::symlink_metadata(&path).is_err() {
        return Ok(());
    }
    let journal = fsx::read_json(&path, 1024 * 1024).ok().and_then(|v| serde_json::from_value::<Journal>(v).ok());
    let Some(mut journal) = journal else {
        // Unreadable: it is written whole or not at all, so this cannot happen mid-switch.
        fs::rename(&path, fsx::unique_path(path.with_extension("json.unreadable")))?;
        return Ok(());
    };
    journal.path = path;
    if !journal.is_ours(paths) {
        fs::rename(&journal.path, fsx::unique_path(journal.path.with_extension("json.refused")))?;
        return Err(Refused::BadJournal.into());
    }
    if !journal.committed && !journal.undoing && journal.claude_ran_on_it(paths) {
        journal.committed = true;
        journal.save()?;
    }
    if journal.committed {
        let email = journal.from.as_deref().and_then(|a| about(&journal.stage, a.to_string()).email);
        let email = email.or_else(|| journal.from.as_deref().and_then(|a| about(&saved_dir(paths, a), a.into()).email));
        journal.finish(paths, email)
    } else {
        journal.undo(paths)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Config, FakeDesktop, LogSink};
    use std::sync::Arc;

    const ADA: &str = "5a1d3c07-8f2e-4b6a-9c1d-2e3f4a5b6c7d";
    const GRACE: &str = "9e31ea7e-1c2d-4e5f-8a9b-0c1d2e3f4a5b";

    struct Mac {
        _tmp: tempfile::TempDir,
        ctx: Arc<Ctx>,
    }

    impl Mac {
        /// Claude's data folder signed in to `account`, with every piece marked by its owner.
        fn new(account: &str) -> Mac {
            let mac = Mac::with_claude(account, false);
            fs::write(mac.data().join("bridge-state.json"), format!("bridge of {account}")).unwrap();
            mac
        }

        fn with_claude(account: &str, running: bool) -> Mac {
            let tmp = tempfile::tempdir().unwrap();
            let mut paths = Paths::new(tmp.path().join("Claude"), tmp.path().join("state"));
            // Never the real ones.
            paths.claude_json = tmp.path().join(".claude.json");
            paths.claude_settings = tmp.path().join(".claude/settings.json");
            paths.projects = vec![tmp.path().join(".claude/projects")];
            paths.desktop_logs = tmp.path().join("Logs");
            fs::create_dir_all(&paths.user_data).unwrap();
            let fake = FakeDesktop { running: Some(running), active: None };
            let ctx = Arc::new(Ctx::new(paths, Config::default(), fake, LogSink::Silent));
            let mac = Mac { _tmp: tmp, ctx };
            mac.sign_in(account);
            mac
        }

        fn data(&self) -> PathBuf {
            self.ctx.paths.user_data.clone()
        }

        /// What Claude does when someone signs in: a fresh session and config keys.
        fn sign_in(&self, account: &str) {
            let data = self.data();
            fs::write(data.join("Cookies"), format!("cookies of {account}")).unwrap();
            fs::write(data.join("Cookies-journal"), "").unwrap();
            for dir in ["Local Storage/leveldb", "IndexedDB", "Session Storage", "WebStorage"] {
                fs::create_dir_all(data.join(dir)).unwrap();
            }
            fs::write(data.join("Local Storage/leveldb/000003.log"), format!("storage of {account}")).unwrap();
            let mut config: Map<String, Value> = fsx::read_json(&data.join("config.json"), 1 << 20)
                .ok()
                .and_then(|v| v.as_object().cloned())
                .unwrap_or_else(|| {
                    serde_json::json!({ "darkMode": "dark", "locale": "en-US" }).as_object().unwrap().clone()
                });
            config.insert("oauth:tokenCacheV2".into(), format!("tokens of {account}").into());
            config.insert("lastKnownAccountUuid".into(), account.into());
            fs::write(data.join("config.json"), desktop_json(&config).unwrap()).unwrap();
        }

        fn owner(&self) -> String {
            fs::read_to_string(self.data().join("Cookies")).unwrap_or_default()
        }

        fn config(&self) -> Map<String, Value> {
            fsx::read_json(&self.data().join("config.json"), 1 << 20).unwrap().as_object().unwrap().clone()
        }

        /// Everything in the trash that holds `text`, as paths from the trash folder.
        fn trashed(&self, text: &str) -> Vec<String> {
            fn walk(dir: &Path, out: &mut Vec<PathBuf>) {
                for e in fs::read_dir(dir).into_iter().flatten().flatten() {
                    if e.path().is_dir() {
                        walk(&e.path(), out);
                    } else {
                        out.push(e.path());
                    }
                }
            }
            let trash = self.ctx.paths.trash_dir();
            let mut files = Vec::new();
            walk(&trash, &mut files);
            files
                .into_iter()
                .filter(|f| fs::read_to_string(f).is_ok_and(|body| body.contains(text)))
                .map(|f| f.strip_prefix(&trash).unwrap().display().to_string())
                .collect()
        }
    }

    #[test]
    fn signing_in_to_another_account_sets_the_first_aside() {
        let mac = Mac::new(ADA);
        let switched = switch(&mac.ctx, Target::SignedOut).unwrap();
        assert_eq!(switched, Switched { from: Some(ADA.into()), to: None });
        // Claude has nobody's sign-in, and keeps every other setting.
        assert!(!mac.data().join("Cookies").exists() && !mac.data().join("Local Storage").exists());
        let config = mac.config();
        assert_eq!(config.get("darkMode"), Some(&Value::from("dark")));
        assert!(KEYS.iter().all(|k| !config.contains_key(*k)));
        assert!(!mac.data().join("bridge-state.json").exists());
        // Ada's is set aside as it was.
        let logins = list(&mac.ctx);
        assert_eq!((logins.signed_in.as_deref(), logins.saved.len()), (None, 1));
        assert_eq!(logins.saved[0].account, ADA);
        let parked = saved_dir(&mac.ctx.paths, ADA);
        assert_eq!(fs::read_to_string(parked.join("Cookies")).unwrap(), format!("cookies of {ADA}"));
        assert!(parked.join("Local Storage/leveldb/000003.log").is_file());
        let keys = fsx::read_json(&parked.join(KEYS_FILE), 1 << 20).unwrap();
        assert_eq!(keys["oauth:tokenCacheV2"], format!("tokens of {ADA}"));
        // Claude's state for the account goes with it instead of being deleted.
        assert_eq!(fs::read_to_string(parked.join("bridge-state.json")).unwrap(), format!("bridge of {ADA}"));
    }

    #[test]
    fn switching_back_and_forth_keeps_each_sign_in_whole() {
        let mac = Mac::new(ADA);
        switch(&mac.ctx, Target::SignedOut).unwrap();
        mac.sign_in(GRACE);
        assert_eq!(list(&mac.ctx).signed_in.as_deref(), Some(GRACE));

        let switched = switch(&mac.ctx, Target::Account(ADA)).unwrap();
        assert_eq!(switched, Switched { from: Some(GRACE.into()), to: Some(ADA.into()) });
        assert_eq!(mac.owner(), format!("cookies of {ADA}"));
        assert_eq!(mac.config()["oauth:tokenCacheV2"], format!("tokens of {ADA}"));
        assert_eq!(mac.config()["lastKnownAccountUuid"], ADA);
        assert_eq!(mac.config()["darkMode"], "dark");
        // Claude makes this one again for the account it opens.
        assert!(!mac.data().join("bridge-state.json").exists());
        let logins = list(&mac.ctx);
        assert_eq!(logins.signed_in.as_deref(), Some(ADA));
        assert_eq!(logins.saved.iter().map(|s| s.account.as_str()).collect::<Vec<_>>(), [GRACE]);
        // A copy is never put back twice: Ada's is live now, so it is no longer saved.
        assert!(!saved_dir(&mac.ctx.paths, ADA).exists());

        // Tokens rotate while Claude runs; switching away saves the newest.
        let mut config = mac.config();
        config.insert("oauth:tokenCacheV2".into(), "rotated tokens of ada".into());
        fs::write(mac.data().join("config.json"), desktop_json(&config).unwrap()).unwrap();
        switch(&mac.ctx, Target::Account(GRACE)).unwrap();
        assert_eq!(mac.owner(), format!("cookies of {GRACE}"));
        let keys = fsx::read_json(&saved_dir(&mac.ctx.paths, ADA).join(KEYS_FILE), 1 << 20).unwrap();
        assert_eq!(keys["oauth:tokenCacheV2"], "rotated tokens of ada");
    }

    #[test]
    fn claude_config_keeps_its_format() {
        let mac = Mac::new(ADA);
        switch(&mac.ctx, Target::SignedOut).unwrap();
        let text = fs::read_to_string(mac.data().join("config.json")).unwrap();
        assert!(text.starts_with("{\n\t\"darkMode\""), "{text}");
        assert!(text.ends_with('}'));
    }

    #[test]
    fn nothing_saved_means_nothing_changes() {
        let mac = Mac::new(ADA);
        let refused = switch(&mac.ctx, Target::Account(GRACE)).unwrap_err();
        assert_eq!(refused.downcast_ref::<Refused>(), Some(&Refused::NothingSaved));
        assert_eq!(mac.owner(), format!("cookies of {ADA}"));
        assert!(mac.data().join("bridge-state.json").exists());
    }

    #[test]
    fn nothing_moves_while_claude_runs() {
        let mac = Mac::with_claude(ADA, true);
        let before = mac.config();
        let refused = switch(&mac.ctx, Target::SignedOut).unwrap_err();
        assert_eq!(refused.downcast_ref::<desktop::NotReady>(), Some(&desktop::NotReady::StillOpen));
        assert_eq!(mac.owner(), format!("cookies of {ADA}"));
        assert_eq!(mac.config(), before);
        assert!(!root(&mac.ctx.paths).exists());
    }

    #[test]
    fn what_is_not_an_account_never_names_a_folder() {
        let mac = Mac::new(ADA);
        switch(&mac.ctx, Target::SignedOut).unwrap();
        mac.sign_in(GRACE);
        let outside = mac.ctx.paths.state_dir.join("config-of-someone-else");
        fs::create_dir_all(&outside).unwrap();
        fs::write(outside.join(KEYS_FILE), "{}").unwrap();
        for bad in ["../config-of-someone-else", "..", "", ADA.to_uppercase().as_str()] {
            let refused = switch(&mac.ctx, Target::Account(bad)).unwrap_err();
            assert_eq!(refused.downcast_ref::<Refused>(), Some(&Refused::NothingSaved), "{bad}");
            let refused = forget(&mac.ctx, bad).unwrap_err();
            assert_eq!(refused.downcast_ref::<Refused>(), Some(&Refused::NothingSaved), "{bad}");
        }
        assert!(outside.join(KEYS_FILE).is_file());
        assert!(saved_dir(&mac.ctx.paths, ADA).join("Cookies").is_file());
    }

    #[cfg(unix)]
    #[test]
    fn a_failed_switch_puts_everything_back() {
        use std::os::unix::fs::PermissionsExt as _;
        let mac = Mac::new(ADA);
        switch(&mac.ctx, Target::SignedOut).unwrap();
        mac.sign_in(GRACE);
        fs::write(mac.data().join("bridge-state.json"), "bridge of grace").unwrap();
        let before = mac.config();
        // Ada's sign-in cannot leave its folder, so the switch fails halfway: Grace's sign-in is
        // already set aside by then.
        let ada = saved_dir(&mac.ctx.paths, ADA);
        fs::set_permissions(&ada, fs::Permissions::from_mode(0o555)).unwrap();
        let result = switch(&mac.ctx, Target::Account(ADA));
        fs::set_permissions(&ada, fs::Permissions::from_mode(0o700)).unwrap();
        assert!(result.is_err());
        assert_eq!(mac.owner(), format!("cookies of {GRACE}"));
        assert!(mac.data().join("Local Storage/leveldb/000003.log").is_file());
        assert_eq!(fs::read_to_string(mac.data().join("bridge-state.json")).unwrap(), "bridge of grace");
        assert_eq!(mac.config(), before);
        assert!(ada.join("Cookies").is_file());
        let root = root(&mac.ctx.paths);
        assert!(!root.join(format!(".{GRACE}.incoming")).exists());
        assert!(!root.join(JOURNAL).exists());
    }

    #[test]
    fn an_interrupted_switch_is_undone() {
        let mac = Mac::new(ADA);
        let root = root(&mac.ctx.paths);
        fsx::create_private_dir_all(&root).unwrap();
        // A switch that set Ada's cookies aside, then stopped.
        let stage = root.join(format!(".{ADA}.incoming"));
        fsx::create_private_dir_all(&stage).unwrap();
        fs::rename(mac.data().join("Cookies"), stage.join("Cookies")).unwrap();
        let journal = Journal {
            from: Some(ADA.into()),
            stage: stage.clone(),
            moves: vec![(mac.data().join("Cookies"), stage.join("Cookies"))],
            path: root.join(JOURNAL),
            ..Journal::default()
        };
        journal.save().unwrap();
        assert!(list(&mac.ctx).interrupted);
        recover(&mac.ctx.paths).unwrap();
        assert_eq!(mac.owner(), format!("cookies of {ADA}"));
        assert!(!stage.exists() && !root.join(JOURNAL).exists());
        assert!(!list(&mac.ctx).interrupted);
    }

    #[test]
    fn a_crash_between_noting_a_move_and_making_it_changes_nothing() {
        let mac = Mac::new(ADA);
        let root = root(&mac.ctx.paths);
        fsx::create_private_dir_all(&root).unwrap();
        let stage = root.join(format!(".{ADA}.incoming"));
        fsx::create_private_dir_all(&stage).unwrap();
        // Noted, and the power went: the cookies never moved.
        let journal = Journal {
            from: Some(ADA.into()),
            stage: stage.clone(),
            moves: vec![(mac.data().join("Cookies"), stage.join("Cookies"))],
            path: root.join(JOURNAL),
            ..Journal::default()
        };
        journal.save().unwrap();
        recover(&mac.ctx.paths).unwrap();
        assert_eq!(mac.owner(), format!("cookies of {ADA}"));
        assert!(!saved_dir(&mac.ctx.paths, ADA).exists(), "this is no stranded sign-in");
        assert!(!stage.exists() && !root.join(JOURNAL).exists());
    }

    #[test]
    fn a_crash_right_after_a_move_loses_nothing() {
        // The journal is saved before each move, so whatever a crash interrupts it knows of. Play a
        // whole switch up to each of its moves in turn.
        for stop_at in 1..=3 {
            let mac = Mac::new(ADA);
            let root = root(&mac.ctx.paths);
            fsx::make_private_dir(&root).unwrap();
            let stage = root.join(format!(".{ADA}.incoming"));
            fsx::create_private_dir_all(&stage).unwrap();
            let mut journal = Journal {
                from: Some(ADA.into()),
                stage: stage.clone(),
                path: root.join(JOURNAL),
                ..Journal::default()
            };
            journal.save().unwrap();
            for name in ITEMS.iter().take(stop_at) {
                journal.moved(mac.data().join(name), stage.join(name)).unwrap();
            }
            let on_disk: Journal = serde_json::from_value(fsx::read_json(&root.join(JOURNAL), 1 << 20).unwrap()).unwrap();
            assert_eq!(on_disk.moves.len(), stop_at);
            recover(&mac.ctx.paths).unwrap();
            assert_eq!(mac.owner(), format!("cookies of {ADA}"), "after {stop_at} move(s)");
            assert!(mac.data().join("Local Storage/leveldb/000003.log").is_file());
            assert!(!stage.exists() && !root.join(JOURNAL).exists());
        }
    }

    #[test]
    fn a_sign_in_that_cannot_go_back_is_kept_not_deleted() {
        let mac = Mac::new(ADA);
        let root = root(&mac.ctx.paths);
        fsx::create_private_dir_all(&root).unwrap();
        // A switch set Ada's cookies aside and stopped; then Claude ran and made new ones.
        let stage = root.join(format!(".{ADA}.incoming"));
        fsx::create_private_dir_all(&stage).unwrap();
        fs::rename(mac.data().join("Cookies"), stage.join("Cookies")).unwrap();
        let before = root.join(CONFIG_BEFORE);
        fs::copy(mac.data().join("config.json"), &before).unwrap();
        let journal = Journal {
            from: Some(ADA.into()),
            stage: stage.clone(),
            moves: vec![(mac.data().join("Cookies"), stage.join("Cookies"))],
            config_before: Some(before),
            path: root.join(JOURNAL),
            ..Journal::default()
        };
        journal.save().unwrap();
        fs::write(mac.data().join("Cookies"), "a new session").unwrap();
        recover(&mac.ctx.paths).unwrap();
        // Claude's new session stays; Ada's is filed as her saved sign-in, keys and all.
        assert_eq!(mac.owner(), "a new session");
        let ada = saved_dir(&mac.ctx.paths, ADA);
        assert_eq!(fs::read_to_string(ada.join("Cookies")).unwrap(), format!("cookies of {ADA}"));
        let keys = fsx::read_json(&ada.join(KEYS_FILE), 1 << 20).unwrap();
        assert_eq!(keys["oauth:tokenCacheV2"], format!("tokens of {ADA}"));
        assert!(!root.join(JOURNAL).exists());
    }

    #[test]
    fn a_stranded_sign_in_goes_to_the_trash_when_the_account_has_one_saved() {
        let mac = Mac::new(ADA);
        let root = root(&mac.ctx.paths);
        let saved = saved_dir(&mac.ctx.paths, ADA);
        fsx::create_private_dir_all(&saved).unwrap();
        fs::write(saved.join(KEYS_FILE), "{}").unwrap();
        fs::write(saved.join("Cookies"), "an older copy").unwrap();
        let stage = root.join(format!(".{ADA}.incoming"));
        fsx::create_private_dir_all(&stage).unwrap();
        fs::rename(mac.data().join("Cookies"), stage.join("Cookies")).unwrap();
        let journal = Journal {
            from: Some(ADA.into()),
            stage: stage.clone(),
            moves: vec![(mac.data().join("Cookies"), stage.join("Cookies"))],
            path: root.join(JOURNAL),
            ..Journal::default()
        };
        journal.save().unwrap();
        fs::write(mac.data().join("Cookies"), "a new session").unwrap();
        recover(&mac.ctx.paths).unwrap();
        assert_eq!(fs::read_to_string(saved.join("Cookies")).unwrap(), "an older copy");
        assert_eq!(mac.trashed(&format!("cookies of {ADA}")).len(), 1);
    }

    #[test]
    fn a_journal_that_points_elsewhere_moves_nothing() {
        let mac = Mac::new(ADA);
        let root = root(&mac.ctx.paths);
        fsx::create_private_dir_all(&root).unwrap();
        let elsewhere = mac.ctx.paths.state_dir.join("elsewhere");
        fs::create_dir_all(&elsewhere).unwrap();
        fs::write(elsewhere.join("secret"), "mine").unwrap();
        let stage = root.join(format!(".{ADA}.incoming"));
        let bad = [
            // A file that is no part of a sign-in, moved anywhere.
            (elsewhere.join("secret"), stage.join("secret")),
            // A sign-in file sent out of the folders a switch uses.
            (mac.data().join("Cookies"), elsewhere.join("Cookies")),
            (root.join("../elsewhere/Cookies"), stage.join("Cookies")),
        ];
        for pair in bad {
            let journal = Journal {
                from: Some(ADA.into()),
                stage: stage.clone(),
                moves: vec![pair],
                path: root.join(JOURNAL),
                ..Journal::default()
            };
            journal.save().unwrap();
            let refused = recover(&mac.ctx.paths).unwrap_err();
            assert_eq!(refused.downcast_ref::<Refused>(), Some(&Refused::BadJournal));
            assert!(!root.join(JOURNAL).exists(), "set aside, so the next switch can go on");
            assert_eq!(fs::read_to_string(elsewhere.join("secret")).unwrap(), "mine");
            assert_eq!(mac.owner(), format!("cookies of {ADA}"));
        }
        // A stage somewhere else, and accounts that are not accounts, count just the same.
        let journal = Journal { stage: elsewhere.clone(), path: root.join(JOURNAL), ..Journal::default() };
        journal.save().unwrap();
        assert!(recover(&mac.ctx.paths).is_err());
        assert!(elsewhere.join("secret").is_file());
        let journal = Journal {
            from: Some("../../elsewhere".into()),
            stage: stage.clone(),
            committed: true,
            path: root.join(JOURNAL),
            ..Journal::default()
        };
        journal.save().unwrap();
        assert!(recover(&mac.ctx.paths).is_err());
        assert!(elsewhere.join("secret").is_file());
    }

    #[test]
    fn a_sign_in_nobody_can_name_goes_to_the_trash() {
        let mac = Mac::new(ADA);
        // Claude's config does not say who this is, yet its session is on disk.
        let mut config = mac.config();
        config.remove("lastKnownAccountUuid");
        fs::write(mac.data().join("config.json"), desktop_json(&config).unwrap()).unwrap();
        let switched = switch(&mac.ctx, Target::SignedOut).unwrap();
        assert_eq!(switched, Switched { from: None, to: None });
        assert!(!mac.data().join("Cookies").exists());
        assert_eq!(mac.trashed(&format!("cookies of {ADA}")).len(), 1);
        assert_eq!(mac.trashed(&format!("tokens of {ADA}")).len(), 1, "with its tokens");
        assert_eq!(mac.trashed(&format!("storage of {ADA}")).len(), 1);
        assert!(!root(&mac.ctx.paths).join(".unfinished.incoming").exists());
    }

    #[test]
    fn what_a_switch_replaces_goes_to_the_trash() {
        let mac = Mac::new(ADA);
        // An older copy of Ada's sign-in is still on file.
        let older = saved_dir(&mac.ctx.paths, ADA);
        fsx::create_private_dir_all(&older).unwrap();
        fs::write(older.join(KEYS_FILE), "{}").unwrap();
        fs::write(older.join("Cookies"), "older cookies of ada").unwrap();
        switch(&mac.ctx, Target::SignedOut).unwrap();
        assert_eq!(fs::read_to_string(older.join("Cookies")).unwrap(), format!("cookies of {ADA}"));
        assert_eq!(mac.trashed("older cookies of ada").len(), 1);
        // What is left of Ada's folder once she is back in use, too.
        mac.sign_in(GRACE);
        switch(&mac.ctx, Target::Account(ADA)).unwrap();
        assert!(!older.exists());
        assert_eq!(mac.trashed(&format!("tokens of {ADA}")).len(), 1);
    }

    #[cfg(unix)]
    #[test]
    fn sign_ins_stay_private_even_if_the_folder_was_not() {
        use std::os::unix::fs::PermissionsExt as _;
        let mode = |p: &Path| fs::metadata(p).unwrap().permissions().mode() & 0o777;
        let mac = Mac::new(ADA);
        let root = root(&mac.ctx.paths);
        fs::create_dir_all(&root).unwrap();
        fs::set_permissions(&root, fs::Permissions::from_mode(0o755)).unwrap();
        switch(&mac.ctx, Target::SignedOut).unwrap();
        assert_eq!(mode(&root), 0o700);
        assert_eq!(mode(&saved_dir(&mac.ctx.paths, ADA)), 0o700);
        assert_eq!(mode(&saved_dir(&mac.ctx.paths, ADA).join(KEYS_FILE)), 0o600);
        // A second switch fills the trash with what is left of the first sign-in.
        mac.sign_in(GRACE);
        switch(&mac.ctx, Target::Account(ADA)).unwrap();
        assert_eq!(mode(&mac.ctx.paths.trash_dir()), 0o700);
    }

    #[cfg(unix)]
    #[test]
    fn a_linked_logins_folder_is_refused() {
        let mac = Mac::new(ADA);
        let elsewhere = mac.ctx.paths.state_dir.join("elsewhere");
        fs::create_dir_all(&elsewhere).unwrap();
        std::os::unix::fs::symlink(&elsewhere, root(&mac.ctx.paths)).unwrap();
        assert!(switch(&mac.ctx, Target::SignedOut).is_err());
        assert_eq!(mac.owner(), format!("cookies of {ADA}"));
        assert_eq!(fs::read_dir(&elsewhere).unwrap().count(), 0);
    }

    /// A switch stopped right before it counted as made: everything moved, config written.
    fn stopped_just_before_commit(mac: &Mac) -> Journal {
        switch(&mac.ctx, Target::SignedOut).unwrap();
        mac.sign_in(GRACE);
        let root = root(&mac.ctx.paths);
        let stage = root.join(format!(".{GRACE}.incoming"));
        fsx::create_private_dir_all(&stage).unwrap();
        let before = root.join(CONFIG_BEFORE);
        fs::copy(mac.data().join("config.json"), &before).unwrap();
        let mut journal = Journal {
            from: Some(GRACE.into()),
            to: Some(ADA.into()),
            stage: stage.clone(),
            config_before: Some(before),
            path: root.join(JOURNAL),
            ..Journal::default()
        };
        journal.save().unwrap();
        let ada = saved_dir(&mac.ctx.paths, ADA);
        for name in ["Cookies", "Local Storage"] {
            journal.moved(mac.data().join(name), stage.join(name)).unwrap();
        }
        let keys: Map<String, Value> =
            KEYS.iter().filter_map(|k| mac.config().get(*k).map(|v| (k.to_string(), v.clone()))).collect();
        fsx::atomic_write(&stage.join(KEYS_FILE), &serde_json::to_vec_pretty(&keys).unwrap(), None, false).unwrap();
        for name in ["Cookies", "Local Storage"] {
            journal.moved(ada.join(name), mac.data().join(name)).unwrap();
        }
        let mut config = mac.config();
        config.insert("oauth:tokenCacheV2".into(), format!("tokens of {ADA}").into());
        config.insert("lastKnownAccountUuid".into(), ADA.into());
        let body = desktop_json(&config).unwrap();
        journal.config_written = Some(checksum(&body));
        journal.save().unwrap();
        fs::write(mac.data().join("config.json"), body).unwrap();
        journal
    }

    #[test]
    fn a_switch_stopped_at_the_last_step_goes_back_whole() {
        let mac = Mac::new(ADA);
        stopped_just_before_commit(&mac);
        recover(&mac.ctx.paths).unwrap();
        assert_eq!(mac.owner(), format!("cookies of {GRACE}"));
        assert_eq!(mac.config()["oauth:tokenCacheV2"], format!("tokens of {GRACE}"));
        assert_eq!(mac.config()["lastKnownAccountUuid"], GRACE);
        assert!(saved_dir(&mac.ctx.paths, ADA).join("Cookies").is_file());
        assert!(!list(&mac.ctx).interrupted);
    }

    #[cfg(unix)]
    #[test]
    fn going_back_can_be_stopped_and_started_again() {
        use std::os::unix::fs::PermissionsExt as _;
        let mac = Mac::new(ADA);
        let journal = stopped_just_before_commit(&mac);
        // The moves go back, then the copy of the config cannot be read: as a crash would stop it.
        let before = journal.config_before.clone().unwrap();
        fs::set_permissions(&before, fs::Permissions::from_mode(0o000)).unwrap();
        assert!(recover(&mac.ctx.paths).is_err());
        fs::set_permissions(&before, fs::Permissions::from_mode(0o600)).unwrap();
        assert_eq!(mac.owner(), format!("cookies of {GRACE}"));
        assert!(list(&mac.ctx).interrupted);
        // Both ends of the moves are there now; they must not read as something Claude made.
        recover(&mac.ctx.paths).unwrap();
        assert_eq!(mac.config()["oauth:tokenCacheV2"], format!("tokens of {GRACE}"));
        assert_eq!(fs::read_to_string(saved_dir(&mac.ctx.paths, ADA).join("Cookies")).unwrap(), format!("cookies of {ADA}"));
        assert!(!list(&mac.ctx).interrupted);
        assert!(!saved_dir(&mac.ctx.paths, GRACE).exists(), "Grace's sign-in is in use, not stranded");
    }

    #[test]
    fn a_switch_stands_if_claude_ran_on_it_before_it_was_finished() {
        let mac = Mac::new(ADA);
        stopped_just_before_commit(&mac);
        // Claude starts on what it finds, Ada, and rotates her tokens.
        let mut config = mac.config();
        config.insert("oauth:tokenCacheV2".into(), "rotated tokens of ada".into());
        fs::write(mac.data().join("config.json"), desktop_json(&config).unwrap()).unwrap();
        recover(&mac.ctx.paths).unwrap();
        assert_eq!(mac.owner(), format!("cookies of {ADA}"));
        assert_eq!(mac.config()["oauth:tokenCacheV2"], "rotated tokens of ada");
        let logins = list(&mac.ctx);
        assert_eq!(logins.saved.iter().map(|s| s.account.as_str()).collect::<Vec<_>>(), [GRACE]);
        assert!(!logins.interrupted);
        assert_eq!(
            fs::read_to_string(saved_dir(&mac.ctx.paths, GRACE).join("Cookies")).unwrap(),
            format!("cookies of {GRACE}")
        );
    }

    #[test]
    fn going_back_that_nearly_finished_is_not_taken_for_claude_having_run() {
        let mac = Mac::new(ADA);
        let journal = stopped_just_before_commit(&mac);
        let root = root(&mac.ctx.paths);
        // Everything is back and the copy of the config is gone; only the journal is left.
        let mut back = Journal { moves: Vec::new(), undoing: true, path: journal.path.clone(), ..journal };
        for (from, to) in std::mem::take(&mut back.moves) {
            fs::rename(to, from).unwrap();
        }
        let ada = saved_dir(&mac.ctx.paths, ADA);
        for name in ["Cookies", "Local Storage"] {
            fs::rename(mac.data().join(name), ada.join(name)).unwrap();
            fs::rename(back.stage.join(name), mac.data().join(name)).unwrap();
        }
        let copy = back.config_before.clone().unwrap();
        fs::copy(&copy, mac.data().join("config.json")).unwrap();
        fs::remove_file(&copy).unwrap();
        back.save().unwrap();
        recover(&mac.ctx.paths).unwrap();
        assert_eq!(mac.owner(), format!("cookies of {GRACE}"));
        assert_eq!(fs::read_to_string(ada.join("Cookies")).unwrap(), format!("cookies of {ADA}"));
        assert!(mac.trashed(&format!("cookies of {ADA}")).is_empty());
        assert!(!root.join(JOURNAL).exists());
    }

    #[test]
    fn tokens_rotated_after_an_early_stop_are_kept() {
        let mac = Mac::new(ADA);
        let root = root(&mac.ctx.paths);
        fsx::create_private_dir_all(&root).unwrap();
        let stage = root.join(format!(".{ADA}.incoming"));
        fsx::create_private_dir_all(&stage).unwrap();
        let before = root.join(CONFIG_BEFORE);
        fs::copy(mac.data().join("config.json"), &before).unwrap();
        // Stopped before anything moved; Claude ran, as it can, and rotated the tokens.
        let journal = Journal {
            from: Some(ADA.into()),
            stage: stage.clone(),
            config_before: Some(before),
            path: root.join(JOURNAL),
            ..Journal::default()
        };
        journal.save().unwrap();
        let mut config = mac.config();
        config.insert("oauth:tokenCacheV2".into(), "rotated tokens of ada".into());
        fs::write(mac.data().join("config.json"), desktop_json(&config).unwrap()).unwrap();
        recover(&mac.ctx.paths).unwrap();
        assert_eq!(mac.config()["oauth:tokenCacheV2"], "rotated tokens of ada");
        assert_eq!(mac.owner(), format!("cookies of {ADA}"));
        assert!(!root.join(JOURNAL).exists());
    }

    #[cfg(unix)]
    #[test]
    fn a_linked_saved_folder_is_neither_offered_nor_followed() {
        let mac = Mac::new(ADA);
        let root = root(&mac.ctx.paths);
        fsx::create_private_dir_all(&root).unwrap();
        let elsewhere = mac.ctx.paths.state_dir.join("elsewhere");
        fs::create_dir_all(&elsewhere).unwrap();
        fs::write(elsewhere.join(KEYS_FILE), "{}").unwrap();
        fs::write(elsewhere.join("Cookies"), "someone else's").unwrap();
        std::os::unix::fs::symlink(&elsewhere, saved_dir(&mac.ctx.paths, GRACE)).unwrap();
        assert!(list(&mac.ctx).saved.is_empty());
        let refused = switch(&mac.ctx, Target::Account(GRACE)).unwrap_err();
        assert_eq!(refused.downcast_ref::<Refused>(), Some(&Refused::NothingSaved));
        assert_eq!(mac.owner(), format!("cookies of {ADA}"));
        assert!(elsewhere.join("Cookies").is_file());
    }

    #[test]
    fn a_switch_that_cannot_tidy_up_still_counts() {
        let mac = Mac::new(ADA);
        switch(&mac.ctx, Target::SignedOut).unwrap();
        mac.sign_in(GRACE);
        // The trash cannot take what is left of Ada's folder.
        fs::write(mac.ctx.paths.trash_dir(), "in the way").unwrap();
        let switched = switch(&mac.ctx, Target::Account(ADA)).unwrap();
        assert_eq!(switched.to.as_deref(), Some(ADA));
        assert_eq!(mac.owner(), format!("cookies of {ADA}"));
        assert!(list(&mac.ctx).interrupted);
        // The next look finishes it.
        fs::remove_file(mac.ctx.paths.trash_dir()).unwrap();
        recover(&mac.ctx.paths).unwrap();
        assert!(!list(&mac.ctx).interrupted);
        assert_eq!(mac.owner(), format!("cookies of {ADA}"));
    }

    #[test]
    fn forgetting_puts_a_saved_sign_in_in_the_trash() {
        let mac = Mac::new(ADA);
        switch(&mac.ctx, Target::SignedOut).unwrap();
        forget(&mac.ctx, ADA).unwrap();
        assert!(list(&mac.ctx).saved.is_empty());
        assert!(!saved_dir(&mac.ctx.paths, ADA).exists());
        assert_eq!(mac.trashed(&format!("cookies of {ADA}")).len(), 1);
    }

    #[test]
    fn the_trash_is_emptied_of_old_sign_ins() {
        let mac = Mac::new(ADA);
        switch(&mac.ctx, Target::SignedOut).unwrap();
        let mut config = mac.ctx.config();
        config.trash_days = 0.0;
        mac.ctx.set_config(config);
        forget(&mac.ctx, ADA).unwrap();
        // Aged past the limit by the clock, not by waiting.
        std::thread::sleep(Duration::from_millis(20));
        snapshot::prune(&mac.ctx, &State::load(&mac.ctx.paths));
        assert!(mac.trashed(&format!("cookies of {ADA}")).is_empty());
    }

    #[test]
    fn a_sign_in_set_aside_four_weeks_ago_is_stale() {
        let fresh = Saved { set_aside_at: fsx::now_secs() - 86_400.0, ..Saved::default() };
        let old = Saved { set_aside_at: fsx::now_secs() - 30.0 * 86_400.0, ..Saved::default() };
        assert!(!fresh.stale() && old.stale());
    }

    #[test]
    fn labels_are_kept_for_the_accounts_set_aside() {
        let mac = Mac::new(ADA);
        let claude_json = mac.ctx.paths.claude_json.clone();
        fs::create_dir_all(claude_json.parent().unwrap()).unwrap();
        let oauth = serde_json::json!({ "oauthAccount": { "accountUuid": ADA, "emailAddress": "ada@lovelace.dev" } });
        fs::write(&claude_json, oauth.to_string()).unwrap();
        switch(&mac.ctx, Target::SignedOut).unwrap();
        assert_eq!(list(&mac.ctx).saved[0].email.as_deref(), Some("ada@lovelace.dev"));
    }

    #[test]
    fn a_label_learned_once_survives_the_next_switches() {
        let mac = Mac::new(ADA);
        let claude_json = mac.ctx.paths.claude_json.clone();
        let oauth = serde_json::json!({ "oauthAccount": { "accountUuid": ADA, "emailAddress": "ada@lovelace.dev" } });
        fs::write(&claude_json, oauth.to_string()).unwrap();
        crate::accounts::add(&mac.ctx).unwrap();
        // The terminal signs in to someone else, so nothing on disk names Ada any more.
        fs::remove_file(&claude_json).unwrap();
        mac.sign_in(GRACE);
        crate::accounts::switch(&mac.ctx, ADA).unwrap();
        crate::accounts::switch(&mac.ctx, GRACE).unwrap();
        assert_eq!(list(&mac.ctx).saved[0].email.as_deref(), Some("ada@lovelace.dev"));
    }
}
