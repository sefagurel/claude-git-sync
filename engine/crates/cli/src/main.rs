//! `cc-same`: the engine of Claude Session Sync. It copies sessions between Claude Desktop's accounts,
//! the terminal and Codex, puts sessions from a backup back, and switches accounts.
//!
//! The desktop app runs this tool for everything that writes, and reads its `--json` output.

use anyhow::{bail, Result};
use cc_same_core::backup_restore;
use cc_same_core::desktop::NotReady;
use cc_same_core::lang;
use cc_same_core::{accounts, apply, codex, live, logins, paths, sessions, terminal};
use cc_same_core::{short, Config, Ctx, FakeDesktop, LogSink, Paths};
use clap::{Parser, Subcommand, ValueEnum};
use serde_json::{json, Value};
use std::path::PathBuf;

#[derive(Parser)]
#[command(name = "cc-same", version, about = "The engine of Claude Session Sync.")]
struct Cli {
    /// Claude Desktop's data folder (default: this platform's location)
    #[arg(long, global = true, env = "CC_SAME_USER_DATA", value_name = "DIR")]
    user_data: Option<PathBuf>,
    /// Where cc-same keeps its state, snapshots and trash
    #[arg(long, global = true, env = "CC_SAME_STATE_DIR", value_name = "DIR")]
    state_dir: Option<PathBuf>,
    /// Print the result as JSON
    #[arg(long, global = true)]
    json: bool,
    #[arg(short, long, global = true)]
    verbose: bool,
    /// The language of what is written for people to read
    #[arg(long, global = true, value_enum, default_value_t = Language::Tr)]
    lang: Language,
    #[command(subcommand)]
    cmd: Cmd,
}

#[derive(Clone, Copy, ValueEnum)]
enum Language {
    Tr,
    En,
}

#[derive(Subcommand)]
enum CodexCmd {
    /// Where Codex's program is; Codex is not started
    Status,
    /// The accounts signed in to Codex
    Accounts,
    /// Which Claude transcripts Codex has a thread of; Codex is not started
    Sent,
    /// Codex's conversations, and how each stands in Claude; Codex is started
    Threads,
    /// Write Codex conversations as Claude Code transcripts and list them in an account (one way)
    Take {
        /// The account folder to list them in, or `terminal` for the transcripts alone
        #[arg(long, value_name = "ID")]
        to: String,
        /// Codex thread ids
        #[arg(required = true)]
        ids: Vec<String>,
    },
    /// Give Codex these Claude conversations through its own importer (one way)
    Send {
        /// Claude transcript ids
        #[arg(required = true)]
        ids: Vec<String>,
    },
    /// Make another signed-in account Codex's active one, without signing out or in
    Switch {
        /// The account's session id, from `codex accounts`
        session: String,
    },
}

#[derive(Subcommand)]
enum RecoverCmd {
    /// The sessions in a backup
    BackupSessions {
        #[arg(long)]
        backup: String,
        #[arg(long, value_name = "DIR")]
        backups: PathBuf,
    },
    /// Put one session from a backup in an account (quit Claude first); with --dry-run, say what would happen
    BackupRestore {
        #[arg(long)]
        backup: String,
        #[arg(long)]
        session: String,
        #[arg(long, value_name = "ID")]
        to: String,
        #[arg(long, value_name = "DIR")]
        backups: PathBuf,
        #[arg(long)]
        dry_run: bool,
        /// Bring a session already there to the backup's (its record; transcripts the backup's only add to)
        #[arg(long)]
        update: bool,
        /// With --update: a session archived there but not in the backup comes out of the archive
        #[arg(long)]
        unarchive: bool,
    },
    /// How each session in a backup stands against an account folder, as a copy between accounts sees it
    BackupCompare {
        #[arg(long)]
        backup: String,
        #[arg(long, value_name = "ID")]
        to: String,
        #[arg(long, value_name = "DIR")]
        backups: PathBuf,
    },
}

#[derive(Subcommand)]
enum Cmd {
    /// Who Claude is signed in to, and the sign-ins kept for switching
    Logins,
    /// Switch Claude to another account (quit Claude first, and start it again afterwards)
    Switch {
        /// Its id or email
        account: String,
    },
    /// Set the sign-in in use aside, so that Claude opens on its sign-in page (quit Claude first)
    Add,
    /// Take an account off the list and put the sign-in kept for it in the trash
    Forget { account: String },
    /// Codex: its accounts, and giving it Claude conversations
    Codex {
        #[command(subcommand)]
        cmd: CodexCmd,
    },
    /// How each session of one account stands in another
    Compare {
        #[arg(long, value_name = "ID")]
        from: String,
        #[arg(long, value_name = "ID")]
        to: String,
    },
    /// Copy chosen sessions from one account to another
    Copy {
        #[arg(long, value_name = "ID")]
        from: String,
        #[arg(long, value_name = "ID")]
        to: String,
        /// Show what would happen and change nothing
        #[arg(long)]
        dry_run: bool,
        /// Claude Projects threads to put under a session standing for their project (JSON written by the app)
        #[arg(long, value_name = "FILE")]
        groups_file: Option<PathBuf>,
        /// Session ids (the part after `local_`)
        #[arg(required = true)]
        sessions: Vec<String>,
    },
    /// List transcripts (terminal sessions) in an account, the way Claude adopts a terminal session
    Adopt {
        #[arg(long, value_name = "ID")]
        to: String,
        /// Transcript ids
        #[arg(required = true)]
        ids: Vec<String>,
    },
    /// Whether Claude's updater is replacing the app right now
    Updating,
    /// Who the terminal is signed in to, and the sessions no account lists
    Terminal,
    /// The sessions open on this Mac right now
    Live,
    /// Sessions from a backup
    Recover {
        #[command(subcommand)]
        cmd: RecoverCmd,
    },
}

fn main() {
    let cli = Cli::parse();
    if let Err(e) = run(cli) {
        eprintln!("cc-same: {e:#}");
        if let Some(code) = error_code(&e) {
            eprintln!("code: {code}");
        }
        std::process::exit(2);
    }
}

/// A name for the errors the desktop app says in its own words.
fn error_code(e: &anyhow::Error) -> Option<&'static str> {
    if let Some(reason) = e.downcast_ref::<NotReady>() {
        return Some(match reason {
            NotReady::StillOpen => "claudeOpen",
            NotReady::Updating => "claudeUpdating",
        });
    }
    if let Some(reason) = e.downcast_ref::<logins::Refused>() {
        return Some(match reason {
            logins::Refused::Unsupported => "unsupported",
            logins::Refused::NothingSaved => "nothingSaved",
            logins::Refused::BadJournal => "badJournal",
        });
    }
    e.downcast_ref::<accounts::Refused>().map(|reason| match reason {
        accounts::Refused::SignedIn => "signedIn",
        accounts::Refused::NoOther => "noOther",
    })
}

fn run(cli: Cli) -> Result<()> {
    lang::set_lang(match cli.lang {
        Language::Tr => lang::Lang::Tr,
        Language::En => lang::Lang::En,
    });
    let user_data = cli.user_data.unwrap_or_else(paths::default_user_data);
    let state_dir = cli.state_dir.unwrap_or_else(paths::default_state_dir);
    // Pretending about Claude is for tests against a copy of the data, never for the real folder.
    let fake = if user_data == paths::default_user_data() { FakeDesktop::default() } else { FakeDesktop::from_env() };
    let paths = Paths::new(user_data, state_dir);
    let config = Config::load(&paths)?;
    let mut ctx = Ctx::new(paths, config, fake, LogSink::Stderr);
    ctx.verbose = cli.verbose;
    let json = cli.json;
    match cli.cmd {
        Cmd::Logins => logins_list(&ctx, json),
        Cmd::Switch { account } => {
            let roster = accounts::observe(&ctx);
            // An id goes as it is: the check that a sign-in is kept for it comes with the switch.
            let target =
                if cc_same_core::is_uuid(&account) { account } else { roster.find(&account)?.account.clone() };
            switched(&accounts::switch(&ctx, &target)?, json)
        }
        Cmd::Add => switched(&accounts::add(&ctx)?, json),
        Cmd::Forget { account } => {
            accounts::remove(&ctx, &account)?;
            print_json(&json!({ "schemaVersion": 1, "forgotten": account }))
        }
        Cmd::Codex { cmd } => codex_command(&ctx, cmd),
        Cmd::Compare { from, to } => {
            print_json(&json!({ "schemaVersion": 1, "sessions": sessions::compare(&ctx, &from, &to)? }))
        }
        Cmd::Copy { from, to, dry_run, groups_file, sessions } => {
            let groups = match groups_file {
                Some(path) => cc_same_core::project_group::read(&path)?,
                None => Vec::new(),
            };
            copy(&ctx, &from, &to, &sessions, &groups, dry_run, json)
        }
        Cmd::Adopt { to, ids } => print_json(&json!({ "schemaVersion": 1, "result": terminal::adopt(&ctx, &to, &ids)? })),
        Cmd::Updating => print_json(&json!({ "schemaVersion": 1, "updating": cc_same_core::desktop::updating() })),
        Cmd::Terminal => terminal_list(&ctx, json),
        Cmd::Live => {
            let open: Vec<_> = ctx.paths.projects.iter().flat_map(|root| live::read(root)).collect();
            print_json(&json!({ "schemaVersion": 1, "sessions": open }))
        }
        Cmd::Recover { cmd } => recover(&ctx, cmd),
    }
}

fn print_json(value: &Value) -> Result<()> {
    println!("{}", serde_json::to_string_pretty(value)?);
    Ok(())
}

fn codex_command(ctx: &Ctx, cmd: CodexCmd) -> Result<()> {
    match cmd {
        CodexCmd::Status => print_json(&json!({ "schemaVersion": 1, "status": codex::status(&ctx.paths) })),
        CodexCmd::Accounts => print_json(&json!({ "schemaVersion": 1, "accounts": codex::accounts(&ctx.paths)? })),
        CodexCmd::Threads => print_json(&json!({ "schemaVersion": 1, "threads": codex::threads(ctx)? })),
        CodexCmd::Take { to, ids } => {
            let to = (to != "terminal").then_some(to);
            print_json(&json!({ "schemaVersion": 1, "result": codex::take(ctx, &ids, to.as_deref())? }))
        }
        CodexCmd::Sent => print_json(&json!({ "schemaVersion": 1, "sent": codex::sent(&ctx.paths) })),
        CodexCmd::Send { ids } => print_json(&json!({ "schemaVersion": 1, "result": codex::send(ctx, &ids)? })),
        CodexCmd::Switch { session } => {
            print_json(&json!({ "schemaVersion": 1, "accounts": codex::switch(ctx, &session)? }))
        }
    }
}

fn recover(ctx: &Ctx, cmd: RecoverCmd) -> Result<()> {
    match cmd {
        RecoverCmd::BackupSessions { backup, backups } => print_json(
            &json!({ "schemaVersion": 1, "sessions": backup_restore::backup_sessions(ctx, &backups, &backup)? }),
        ),
        RecoverCmd::BackupRestore { backup, session, to, backups, dry_run, update, unarchive } => {
            if dry_run {
                print_json(&json!({
                    "schemaVersion": 1,
                    "plan": backup_restore::restore_plan(ctx, &backups, &backup, &session, &to, update, unarchive)?,
                }))
            } else {
                print_json(&json!({
                    "schemaVersion": 1,
                    "done": backup_restore::restore_session(ctx, &backups, &backup, &session, &to, update, unarchive)?,
                }))
            }
        }
        RecoverCmd::BackupCompare { backup, to, backups } => print_json(&json!({
            "schemaVersion": 1,
            "sessions": backup_restore::compare(ctx, &backups, &backup, &to)?,
        })),
    }
}

fn logins_list(ctx: &Ctx, as_json: bool) -> Result<()> {
    logins::recover_if_idle(ctx);
    let found = logins::list(ctx);
    if as_json {
        let saved: Vec<Value> = found
            .saved
            .iter()
            .map(|s| json!({ "account": s.account, "email": s.email, "setAsideAt": s.set_aside_at, "stale": s.stale() }))
            .collect();
        // Emails seen before, kept after Claude signs out of an account.
        let known: Vec<Value> = accounts::emails(&ctx.paths)
            .into_iter()
            .map(|(account, email)| json!({ "account": account, "email": email }))
            .collect();
        return print_json(&json!({
            "schemaVersion": 1,
            "supported": found.supported,
            "signedIn": found.signed_in,
            "saved": saved,
            "known": known,
            "interrupted": found.interrupted,
        }));
    }
    println!("Signed in: {}", found.signed_in.as_deref().unwrap_or("nobody"));
    for s in &found.saved {
        let who = s.email.clone().unwrap_or_else(|| format!("Account {}", short(&s.account)));
        let stale = if s.stale() { "  probably expired" } else { "" };
        println!("  {who}{stale}");
    }
    Ok(())
}

fn switched(done: &logins::Switched, as_json: bool) -> Result<()> {
    if as_json {
        return print_json(&json!({ "schemaVersion": 1, "from": done.from, "to": done.to }));
    }
    match &done.to {
        Some(account) => println!("Claude opens signed in to {} when you start it.", short(account)),
        None => println!("Claude opens on its sign-in page when you start it."),
    }
    Ok(())
}

fn copy(
    ctx: &Ctx,
    from: &str,
    to: &str,
    chosen: &[String],
    groups: &[cc_same_core::project_group::Group],
    dry_run: bool,
    as_json: bool,
) -> Result<()> {
    let (plan, out) = if dry_run {
        (sessions::plan_copy(ctx, from, to, chosen, groups)?, apply::Outcome::default())
    } else {
        sessions::copy(ctx, from, to, chosen, groups)?
    };
    // A session made to stand for a project is not one of the sessions copied.
    let written = if dry_run { plan.sessions.clone() } else { sessions::written_sessions(&out) };
    let (made, copied): (Vec<String>, Vec<String>) = if dry_run {
        (plan.placeholders.clone(), written)
    } else {
        written.into_iter().partition(|id| plan.placeholders.contains(id))
    };
    if as_json {
        return print_json(&json!({
            "schemaVersion": 1,
            "dryRun": dry_run,
            "copied": copied,
            "placeholders": made,
            "skipped": plan.skipped,
            "skippedLoaded": out.skipped_loaded,
            "targetLoaded": plan.target_loaded,
            "seededWhileLoaded": out.seeded_while_loaded.values().sum::<usize>(),
            "errors": out.errors,
            "snapshot": out.snapshot,
            "snapshotPath": out.snapshot.as_ref().map(|id| ctx.paths.snapshots_dir().join(id)),
        }));
    }
    if dry_run {
        println!("Would copy {} session(s).", copied.len());
    } else {
        println!("Copied {} session(s).", copied.len());
    }
    if !made.is_empty() {
        println!("Made {} session(s) standing for a Claude project.", made.len());
    }
    for s in &plan.skipped {
        println!("  skipped {}: {:?}", short(&s.session), s.why);
    }
    if plan.target_loaded && !dry_run && !plan.sessions.is_empty() {
        println!("Claude has that account open: they show after it reloads its list.");
    }
    if !out.errors.is_empty() {
        for e in &out.errors {
            eprintln!("{e}");
        }
        bail!("{} change(s) failed", out.errors.len());
    }
    Ok(())
}

fn terminal_list(ctx: &Ctx, as_json: bool) -> Result<()> {
    let login = terminal::login(ctx);
    let found = terminal::scan(ctx);
    if as_json {
        return print_json(&json!({ "schemaVersion": 1, "login": login, "sessions": found }));
    }
    match &login {
        Some(l) => println!("Terminal signed in to {} ({})", l.email.as_deref().unwrap_or("unknown"), short(&l.account)),
        None => println!("The terminal is not signed in."),
    }
    println!("{} session(s) no account lists:", found.len());
    for s in &found {
        let title = s.title.as_deref().or(s.command.as_deref()).unwrap_or("(untitled)");
        println!("  {}  {:?}  {}  {title}", short(&s.id), s.source, s.cwd.as_deref().unwrap_or("-"));
    }
    Ok(())
}
