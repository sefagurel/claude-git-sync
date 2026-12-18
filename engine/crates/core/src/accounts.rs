//! The accounts seen so far: who Claude was signed in to.
//!
//! An account joins by itself the first time Claude is seen signed in to it, or when a sign-in is
//! kept for it, and keeps its place until it is removed. The switching itself is [`crate::logins`]'s.

use crate::apply::Lock;
use crate::ctx::Ctx;
use crate::paths::Paths;
use crate::{desktop, fsx, logins, scan};
use anyhow::{Context as _, Result};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::fs;
use std::time::Duration;

/// One account in the list.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Slot {
    /// Its place in the list, from 1.
    pub number: u32,
    /// The account's UUID, as Claude names it.
    pub account: String,
    pub email: Option<String>,
    /// When it joined (Unix seconds, whole ones: they read back from JSON exactly as written).
    pub added_at: f64,
    /// Organizations Claude was seen using it with, to tell its plan usage apart.
    pub orgs: Vec<String>,
}

impl Slot {
    /// The email, or `Account 1a2b3c4d` when it is not known.
    pub fn label(&self) -> String {
        self.email.clone().unwrap_or_else(|| format!("Account {}", crate::short(&self.account)))
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Roster {
    pub version: u32,
    /// In number order.
    pub slots: Vec<Slot>,
}

impl Roster {
    /// The list as saved; empty when there is none (or it cannot be read).
    pub fn load(paths: &Paths) -> Roster {
        read(paths).unwrap_or_default()
    }

    pub fn slot(&self, account: &str) -> Option<&Slot> {
        self.slots.iter().find(|s| s.account == account)
    }

    fn next_number(&self) -> u32 {
        self.slots.iter().map(|s| s.number).max().unwrap_or(0) + 1
    }

    /// Add `account` at the end, unless it is in the list already.
    fn join(&mut self, account: &str, email: Option<String>, now: f64) {
        if self.slot(account).is_none() && crate::is_uuid(account) {
            let number = self.next_number();
            let slot = Slot { number, account: account.into(), email, added_at: now.trunc(), ..Slot::default() };
            self.slots.push(slot);
        }
    }

    fn sort(&mut self) {
        self.slots.sort_by_key(|s| s.number);
    }

    /// The one account `query` names: its number, email, or the start of its ID.
    pub fn find(&self, query: &str) -> Result<&Slot, NotFound> {
        let query = query.trim();
        if let Ok(number) = query.parse::<u32>() {
            return self.slots.iter().find(|s| s.number == number).ok_or_else(|| NotFound::None(query.into()));
        }
        let lower = query.to_lowercase();
        let hits: Vec<&Slot> = self
            .slots
            .iter()
            .filter(|s| {
                s.email.as_ref().is_some_and(|e| e.eq_ignore_ascii_case(query))
                    || (lower.len() >= 4 && s.account.starts_with(&lower))
            })
            .collect();
        match hits.as_slice() {
            [one] => Ok(one),
            [] => Err(NotFound::None(query.into())),
            many => Err(NotFound::Several(many.iter().map(|s| s.label()).collect())),
        }
    }
}

fn read(paths: &Paths) -> Result<Roster, ReadError> {
    let raw = match fs::read(paths.roster_file()) {
        Ok(raw) => raw,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Roster::default()),
        Err(_) => return Err(ReadError::Io),
    };
    let mut roster: Roster = serde_json::from_slice(&raw).map_err(|_| ReadError::Unreadable)?;
    roster.sort();
    Ok(roster)
}

enum ReadError {
    Io,
    /// Not JSON we understand: someone's edit gone wrong (ours are written whole or not at all).
    Unreadable,
}

/// Change the list under its lock, starting from what is saved now, and save it if it changed.
fn edit<T>(paths: &Paths, change: impl FnOnce(&mut Roster) -> Result<T>) -> Result<(T, Roster)> {
    let _lock = Lock::acquire_at(&paths.state_dir.join("accounts.lock"), Duration::from_secs(5))?;
    let mut roster = match read(paths) {
        Ok(roster) => roster,
        Err(ReadError::Io) => anyhow::bail!("cannot read {}", paths.roster_file().display()),
        Err(ReadError::Unreadable) => {
            // Keep it, out of the way, rather than overwrite it.
            let aside = fsx::unique_path(paths.roster_file().with_extension("json.unreadable"));
            fs::rename(paths.roster_file(), &aside).context("setting an unreadable accounts.json aside")?;
            Roster::default()
        }
    };
    let before = roster.clone();
    let out = change(&mut roster)?;
    roster.sort();
    if roster.slots != before.slots {
        roster.version = 1;
        fsx::create_private_dir_all(&paths.state_dir)?;
        let mut body = serde_json::to_vec_pretty(&roster)?;
        body.push(b'\n');
        fsx::atomic_write(&paths.roster_file(), &body, None, false)?;
    }
    Ok((out, roster))
}

/// Bring the list up to date with what Claude shows, and return it. The account Claude is signed
/// in to and every account with a sign-in kept join, emails are filled in, and the organizations
/// the signed-in account was seen using are noted. Writes only when something changed.
pub fn observe(ctx: &Ctx) -> Roster {
    let paths = &ctx.paths;
    let now = fsx::now_secs();
    let signed_in = desktop::last_known_account(ctx);
    let kept = logins::list(ctx).saved;
    let labels = scan::account_labels(ctx);
    let update = |roster: &mut Roster| {
        if let Some(account) = &signed_in {
            roster.join(account, labels.get(account).cloned(), now);
        }
        for saved in &kept {
            roster.join(&saved.account, saved.email.clone().or_else(|| labels.get(&saved.account).cloned()), now);
        }
        for slot in &mut roster.slots {
            if let Some(email) = labels.get(&slot.account) {
                if slot.email.as_ref() != Some(email) {
                    slot.email = Some(email.clone());
                }
            }
        }
    };
    let saved = Roster::load(paths);
    let mut wanted = saved.clone();
    update(&mut wanted);
    if wanted == saved {
        return saved;
    }
    match edit(paths, |roster| {
        update(roster);
        Ok(())
    }) {
        Ok(((), roster)) => roster,
        Err(e) => {
            ctx.debug(format!("updating the account list: {e:#}"));
            wanted
        }
    }
}

/// The emails the list knows, by account. They stay after Claude has signed out of an account and
/// nothing else on this Mac names it any more.
pub fn emails(paths: &Paths) -> BTreeMap<String, String> {
    Roster::load(paths).slots.into_iter().filter_map(|s| Some((s.account, s.email?))).collect()
}

/// Why an account could not be found.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum NotFound {
    None(String),
    /// These accounts all match.
    Several(Vec<String>),
}

impl std::fmt::Display for NotFound {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            NotFound::None(query) => write!(f, "no account called {query} (see `cc-same accounts`)"),
            NotFound::Several(names) => write!(f, "that could be {}", names.join(" or ")),
        }
    }
}

impl std::error::Error for NotFound {}

/// Why a change to the list was not made.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Refused {
    /// Claude is signed in to it, so it would join again right away.
    SignedIn,
    /// No other account has a sign-in kept.
    NoOther,
}

impl std::fmt::Display for Refused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Refused::SignedIn => "Claude is signed in to that account; switch to another one first",
            Refused::NoOther => "no other account to switch to: sign in to one in Claude first",
        })
    }
}

impl std::error::Error for Refused {}

/// Take an account off the list and put the sign-in kept for it in the trash. Its sessions stay; it
/// joins again the next time Claude is signed in to it.
pub fn remove(ctx: &Ctx, account: &str) -> Result<()> {
    if desktop::last_known_account(ctx).as_deref() == Some(account) {
        return Err(Refused::SignedIn.into());
    }
    logins::forget(ctx, account)?;
    edit(&ctx.paths, |roster| {
        roster.slots.retain(|s| s.account != account);
        Ok(())
    })?;
    Ok(())
}

/// Switch Claude to `account`, keeping the one in use, and note what changed in the list. Claude
/// must be closed.
pub fn switch(ctx: &Ctx, account: &str) -> Result<logins::Switched> {
    let done = logins::switch(ctx, logins::Target::Account(account))?;
    observe(ctx);
    Ok(done)
}

/// Set the sign-in in use aside so that Claude opens on its sign-in page, to add an account; the
/// one in use is kept and stays in the list. Claude must be closed.
pub fn add(ctx: &Ctx) -> Result<logins::Switched> {
    let done = logins::switch(ctx, logins::Target::SignedOut)?;
    observe(ctx);
    Ok(done)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Config, FakeDesktop, LogSink};
    use std::sync::Arc;

    const ADA: &str = "aaaaaaaa-0000-4000-8000-000000000001";
    const BOB: &str = "bbbbbbbb-0000-4000-8000-000000000002";
    const CY: &str = "cccccccc-0000-4000-8000-000000000003";

    struct Mac {
        _tmp: tempfile::TempDir,
        ctx: Arc<Ctx>,
    }

    impl Mac {
        fn new() -> Mac {
            let tmp = tempfile::tempdir().unwrap();
            let mut paths = Paths::new(tmp.path().join("Claude"), tmp.path().join("state"));
            paths.claude_json = tmp.path().join(".claude.json");
            paths.claude_settings = tmp.path().join(".claude/settings.json");
            paths.projects = vec![tmp.path().join(".claude/projects")];
            paths.desktop_logs = tmp.path().join("Logs");
            fs::create_dir_all(&paths.user_data).unwrap();
            fs::create_dir_all(&paths.desktop_logs).unwrap();
            let fake = FakeDesktop { running: Some(false), active: None };
            Mac { _tmp: tmp, ctx: Arc::new(Ctx::new(paths, Config::default(), fake, LogSink::Silent)) }
        }

        fn signed_in(&self, account: &str) {
            let config = serde_json::json!({ "lastKnownAccountUuid": account });
            fs::write(self.ctx.paths.desktop_config(), config.to_string()).unwrap();
        }

        fn kept(&self, account: &str, email: &str) {
            let dir = self.ctx.paths.state_dir.join("logins").join(account);
            fs::create_dir_all(&dir).unwrap();
            fs::write(dir.join("config.json"), "{}").unwrap();
            let about = serde_json::json!({ "account": account, "email": email, "setAsideAt": fsx::now_secs() });
            fs::write(dir.join("about.json"), about.to_string()).unwrap();
        }
    }

    fn slot(number: u32, account: &str) -> Slot {
        Slot {
            number,
            account: account.into(),
            email: Some(format!("{}@example.com", &account[..1])),
            ..Slot::default()
        }
    }

    #[test]
    fn accounts_join_by_themselves_and_keep_their_numbers() {
        let mac = Mac::new();
        assert!(observe(&mac.ctx).slots.is_empty());
        mac.signed_in(BOB);
        let roster = observe(&mac.ctx);
        let listed: Vec<_> = roster.slots.iter().map(|s| (s.number, s.account.as_str(), s.email.clone())).collect();
        assert_eq!(listed, [(1, BOB, None)]);
        // Saved, and the same on the next look.
        assert_eq!(Roster::load(&mac.ctx.paths), roster);
        assert_eq!(observe(&mac.ctx), roster);
        // An email learned later fills in; a further account takes the next number.
        fs::write(
            &mac.ctx.paths.claude_json,
            serde_json::json!({ "oauthAccount": { "accountUuid": BOB, "emailAddress": "bob@example.com" } })
                .to_string(),
        )
        .unwrap();
        mac.signed_in(CY);
        let roster = observe(&mac.ctx);
        assert_eq!(roster.slot(BOB).unwrap().email.as_deref(), Some("bob@example.com"));
        assert_eq!(roster.slot(CY).unwrap().number, 2);
    }

    #[test]
    fn an_email_stays_known_after_claude_signs_out_of_the_account() {
        let mac = Mac::new();
        let terminal = |oauth: serde_json::Value| {
            fs::write(&mac.ctx.paths.claude_json, serde_json::json!({ "oauthAccount": oauth }).to_string()).unwrap()
        };
        mac.signed_in(BOB);
        terminal(serde_json::json!({ "accountUuid": BOB, "emailAddress": "bob@example.com" }));
        observe(&mac.ctx);
        // Claude and the terminal move on to Ada: nothing on this Mac names Bob's email any more.
        mac.signed_in(ADA);
        terminal(serde_json::json!({ "accountUuid": ADA }));
        observe(&mac.ctx);
        let known = emails(&mac.ctx.paths);
        assert_eq!(known.get(BOB).map(String::as_str), Some("bob@example.com"));
        assert!(!known.contains_key(ADA));
    }

    #[test]
    fn an_unreadable_list_is_set_aside_not_overwritten() {
        let mac = Mac::new();
        fs::create_dir_all(&mac.ctx.paths.state_dir).unwrap();
        fs::write(mac.ctx.paths.roster_file(), "{ not json").unwrap();
        mac.signed_in(ADA);
        assert_eq!(observe(&mac.ctx).slots.len(), 1);
        let aside = mac.ctx.paths.state_dir.join("accounts.json.unreadable");
        assert_eq!(fs::read_to_string(aside).unwrap(), "{ not json");
    }

    #[test]
    fn a_kept_sign_in_joins_the_list() {
        let mac = Mac::new();
        mac.signed_in(BOB);
        mac.kept(ADA, "ada@lovelace.dev");
        let roster = observe(&mac.ctx);
        let listed: Vec<_> = roster.slots.iter().map(|s| (s.number, s.account.as_str(), s.email.clone())).collect();
        assert_eq!(listed, [(1, BOB, None), (2, ADA, Some("ada@lovelace.dev".into()))]);
    }

    #[test]
    fn accounts_are_found_by_number_email_or_id() {
        let roster = Roster { version: 1, slots: vec![slot(1, ADA), slot(2, BOB)] };
        assert_eq!(roster.find("2").unwrap().account, BOB);
        assert_eq!(roster.find("B@Example.com").unwrap().account, BOB);
        assert_eq!(roster.find("bbbb").unwrap().account, BOB);
        assert_eq!(roster.find("3"), Err(NotFound::None("3".into())));
        assert!(matches!(roster.find("abc"), Err(NotFound::None(_))));
    }

    #[test]
    fn removing_an_account_forgets_its_sign_in() {
        let mac = Mac::new();
        mac.signed_in(ADA);
        mac.kept(BOB, "bob@example.com");
        observe(&mac.ctx);
        let refused = remove(&mac.ctx, ADA).unwrap_err();
        assert_eq!(refused.downcast_ref::<Refused>(), Some(&Refused::SignedIn));
        remove(&mac.ctx, BOB).unwrap();
        assert!(logins::list(&mac.ctx).saved.is_empty());
        assert_eq!(observe(&mac.ctx).slots.iter().map(|s| s.account.as_str()).collect::<Vec<_>>(), [ADA]);
    }
}
