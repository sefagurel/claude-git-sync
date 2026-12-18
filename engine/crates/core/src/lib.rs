//! Keep Claude Desktop's local sessions identical across all your accounts.
//!
//! Claude Desktop keeps one session index per account and organization, e.g. on macOS
//! `~/Library/Application Support/Claude/claude-code-sessions/<account>/<org>/local_<uuid>.json`.
//! Transcripts live in `~/.claude/projects` and are shared, so after an account switch the
//! history is still on disk; only the new account's index is empty.
//!
//! How every index is kept identical:
//! * Every linked index stays a real folder. Desktop 2.x opens its storage folder with
//!   `O_DIRECTORY|O_NOFOLLOW` and silently stops saving sessions through a symlink.
//! * One writer at a time. Desktop writes only the loaded account's index and reads it only
//!   when that account loads. We never modify an index Desktop has loaded; we mirror it to
//!   the others and catch it up after an account switch or a quit.
//! * Per session the newest file wins; mtimes travel with copies, so a copy never looks newer
//!   than its source. Deletions travel as Desktop's own `deleted_<id>` markers.
//! * Account-bound fields (org connectors, Remote Control mirrors, published artifacts, pins)
//!   stay with the account that owns them.
//! * Nothing is hard-deleted: copy-on-write snapshots before changes, a trash folder for
//!   anything removed or replaced.
//!
//! This copy (see `UPSTREAM.md`) has no updater and no network code. The desktop app runs its
//! command-line tool when asked; the background agent runs only while someone has it turned on, and
//! account switching only moves files, with Claude closed by the app first.

pub mod accounts;
pub mod apply;
pub mod backup_restore;
pub mod codex;
pub mod config;
pub mod desktop;
pub mod fsx;
pub mod home_remap;
pub mod lang;
pub mod live;
pub mod logins;
pub mod model;
pub mod paths;
pub mod project_group;
pub mod scan;
pub mod sessions;
pub mod snapshot;
pub mod sqlite;
pub mod terminal;
pub mod transcript;

mod ctx;

pub use config::{Config, State};
pub use ctx::{Ctx, FakeDesktop, LogSink, Logger};
pub use model::*;
pub use paths::Paths;

pub const VERSION: &str = env!("CARGO_PKG_VERSION");
