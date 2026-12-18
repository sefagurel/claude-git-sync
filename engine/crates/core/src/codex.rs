//! Codex: the accounts signed in to it, and giving it Claude conversations.
//!
//! Codex is reached through its own app server only (`codex app-server`, JSON-RPC on standard input
//! and output: the program the Codex app itself talks to). Nothing here writes Codex's files, and its
//! sign-in file is never read.
//! * Its importer (`externalAgentConfig/import`) makes a thread of a Claude transcript and, asked again
//!   later, adds only what is new. It reads transcripts only under `$HOME/.claude/projects`, so its
//!   server is given a home of our own (`<state>/codex/home`) that holds a clone of each transcript:
//!   nothing is added to Claude's folders, and a clone takes no room.
//! * Once a thread went on in Codex, or was archived or deleted there, the importer leaves that path
//!   alone for good: the conversation goes in again under a folder of its own (`<folder>~<n>`).
//! * Codex to Claude: a thread is read through the server (`thread/read`), whatever form Codex keeps
//!   it in, and written as a Claude Code transcript under an id made from the thread's, so carrying it
//!   again finds the same file and adds only Codex's new turns. Listing it in an account is
//!   [`crate::terminal::adopt`]'s.
//! * Accounts: `accountSession/list` and `accountSession/switch` with the user's own home.

use crate::apply::Lock;
use crate::ctx::Ctx;
use crate::lang::say;
use crate::model::Surface;
use crate::paths::Paths;
use crate::sqlite::Db;
use crate::{fsx, scan, terminal};
use anyhow::{anyhow, bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::{self, File, OpenOptions};
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

/// How many transcripts one request to Codex's importer carries.
const BATCH: usize = 20;
/// Longest tool output written into a carried conversation, in characters.
const MAX_CARRIED_OUTPUT: usize = 4_000;
/// Claude Code cuts a project folder's name here and adds a hash of the path.
const MAX_FOLDER_NAME: usize = 200;

fn dir(paths: &Paths) -> PathBuf {
    paths.state_dir.join("codex")
}

/// The home Codex's server is started with: its importer finds the clones under it.
fn home(paths: &Paths) -> PathBuf {
    dir(paths).join("home")
}

fn feeds(paths: &Paths) -> PathBuf {
    home(paths).join(".claude").join("projects")
}

#[derive(Clone, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    /// The Codex program found, if any.
    pub program: Option<PathBuf>,
}

pub fn status(paths: &Paths) -> Status {
    Status { program: program(paths) }
}

#[derive(Clone, Debug)]
pub struct Feed {
    pub path: PathBuf,
    pub cwd: String,
    pub title: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Imported {
    /// The thread it became, or was added to.
    Thread(String),
    /// Neither taken nor refused: the thread went on in Codex, and its importer leaves it alone.
    Declined,
    Failed(String),
}

/// The Codex program: `CC_SAME_CODEX_BIN`, the one inside the ChatGPT or Codex app, or one on `PATH`.
pub fn program(paths: &Paths) -> Option<PathBuf> {
    if let Some(given) = std::env::var_os("CC_SAME_CODEX_BIN") {
        return Some(PathBuf::from(given)).filter(|p| p.is_file());
    }
    let mut candidates = Vec::new();
    for apps in [PathBuf::from("/Applications"), paths.home.join("Applications")] {
        for app in ["ChatGPT.app", "Codex.app"] {
            let resources = apps.join(app).join("Contents/Resources");
            candidates.push(resources.join("codex-cli/CodexCLI.app/Contents/MacOS/codex"));
            candidates.push(resources.join("codex"));
        }
    }
    for folder in std::env::var_os("PATH").map(|p| std::env::split_paths(&p).collect::<Vec<_>>()).unwrap_or_default() {
        candidates.push(folder.join("codex"));
    }
    for folder in ["/opt/homebrew/bin", "/usr/local/bin"] {
        candidates.push(Path::new(folder).join("codex"));
    }
    candidates.into_iter().find(|p| p.is_file())
}

/// `codex app-server`, spoken to over its standard input and output.
struct Server {
    child: Child,
    stdin: ChildStdin,
    rx: mpsc::Receiver<Value>,
    next: u64,
    notes: Vec<Value>,
}

impl Server {
    fn start(program: &Path, codex_home: &Path, home: &Path, log: &Path) -> Result<Server> {
        let err = File::create(log)?;
        let mut child = Command::new(program)
            .arg("app-server")
            .env("CODEX_HOME", codex_home)
            .env("HOME", home)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(err)
            .spawn()
            .with_context(|| format!("starting {}", program.display()))?;
        let stdin = child.stdin.take().context("no input to Codex")?;
        let stdout = child.stdout.take().context("no output from Codex")?;
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            for line in BufReader::new(stdout).lines() {
                let Ok(line) = line else { break };
                if let Ok(value) = serde_json::from_str::<Value>(line.trim()) {
                    if tx.send(value).is_err() {
                        break;
                    }
                }
            }
        });
        let mut server = Server { child, stdin, rx, next: 0, notes: Vec::new() };
        server.call(
            "initialize",
            json!({
                "clientInfo": { "name": "claude-session-sync", "title": "Claude Session Sync", "version": crate::VERSION },
                "capabilities": { "experimentalApi": true },
            }),
            Duration::from_secs(60),
        )?;
        server.send(&json!({ "method": "initialized" }))?;
        Ok(server)
    }

    fn send(&mut self, message: &Value) -> Result<()> {
        writeln!(self.stdin, "{message}")?;
        self.stdin.flush()?;
        Ok(())
    }

    fn receive(&mut self, until: Instant, waiting_for: &str) -> Result<Value> {
        let left = until.checked_duration_since(Instant::now()).unwrap_or_default();
        match self.rx.recv_timeout(left) {
            Ok(message) => Ok(message),
            Err(mpsc::RecvTimeoutError::Timeout) => bail!("Codex did not answer {waiting_for} in time"),
            Err(mpsc::RecvTimeoutError::Disconnected) => bail!("Codex stopped while answering {waiting_for}"),
        }
    }

    /// Something the server sent that is not the answer looked for.
    fn aside(&mut self, message: Value) -> Result<()> {
        match (message.get("method"), message.get("id")) {
            // A request of its own (an approval): nothing here starts work, so none is given.
            (Some(_), Some(id)) => {
                let id = id.clone();
                self.send(&json!({ "id": id, "error": { "code": -32601, "message": "not supported" } }))
            }
            (Some(_), None) => {
                self.notes.push(message);
                Ok(())
            }
            _ => Ok(()),
        }
    }

    fn call(&mut self, method: &str, params: Value, timeout: Duration) -> Result<Value> {
        self.next += 1;
        let id = self.next;
        self.send(&json!({ "id": id, "method": method, "params": params }))?;
        let until = Instant::now() + timeout;
        loop {
            let message = self.receive(until, method)?;
            if message.get("method").is_none() && message.get("id").and_then(Value::as_u64) == Some(id) {
                if let Some(error) = message.get("error") {
                    let said = error.get("message").and_then(Value::as_str).unwrap_or("an error");
                    bail!("Codex refused {method}: {said}");
                }
                return Ok(message.get("result").cloned().unwrap_or(Value::Null));
            }
            self.aside(message)?;
        }
    }

    /// The parameters of the first notification `method` that `fits`.
    fn wait(&mut self, method: &str, fits: impl Fn(&Value) -> bool, timeout: Duration) -> Result<Value> {
        let is = |m: &Value| m.get("method").and_then(Value::as_str) == Some(method) && fits(&m["params"]);
        if let Some(at) = self.notes.iter().position(is) {
            return Ok(self.notes.remove(at)["params"].clone());
        }
        let until = Instant::now() + timeout;
        loop {
            let message = self.receive(until, method)?;
            if is(&message) {
                return Ok(message["params"].clone());
            }
            self.aside(message)?;
        }
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

struct AppServer {
    server: Server,
    codex_home: PathBuf,
}

impl AppServer {
    fn start(program: &Path, paths: &Paths) -> Result<AppServer> {
        fsx::create_private_dir_all(&feeds(paths))?;
        let server = Server::start(program, &paths.codex_home, &home(paths), &dir(paths).join("server.log"))?;
        Ok(AppServer { server, codex_home: paths.codex_home.clone() })
    }

    /// The threads in Codex's list: not archived, no sub-agents.
    fn threads(&mut self) -> Result<Vec<Thread>> {
        let mut out = Vec::new();
        let mut cursor = Value::Null;
        // At most ten thousand threads.
        for _ in 0..100 {
            let page = self.server.call("thread/list", json!({ "limit": 100, "cursor": cursor }), Duration::from_secs(120))?;
            out.extend(page.get("data").and_then(Value::as_array).into_iter().flatten().filter_map(thread_of));
            match page.get("nextCursor").and_then(Value::as_str) {
                Some(next) => cursor = json!(next),
                None => break,
            }
        }
        Ok(out)
    }

    /// A thread, with its turns oldest first.
    fn read(&mut self, id: &str) -> Result<(Thread, Vec<Turn>)> {
        let read = self.server.call("thread/read", json!({ "threadId": id, "includeTurns": true }), Duration::from_secs(300))?;
        let thread = thread_of(&read["thread"]).context("Codex did not give that thread")?;
        let turns = read["thread"].get("turns").and_then(Value::as_array).into_iter().flatten().map(turn_of).collect();
        Ok((thread, turns))
    }

    /// Have Codex's importer take these transcripts, one answer each.
    fn import(&mut self, feeds: &[Feed]) -> Result<Vec<Imported>> {
        let sessions: Vec<Value> =
            feeds.iter().map(|f| json!({ "cwd": f.cwd, "path": f.path.to_string_lossy(), "title": f.title })).collect();
        let started = self.server.call(
            "externalAgentConfig/import",
            json!({
                "migrationItems": [{ "itemType": "SESSIONS", "description": "Claude Session Sync", "cwd": null,
                                     "details": { "sessions": sessions } }],
                "source": "claude-session-sync",
            }),
            Duration::from_secs(120),
        )?;
        let import = started.get("importId").and_then(Value::as_str).context("Codex gave the import no id")?.to_string();
        let done = self.server.wait(
            "externalAgentConfig/import/completed",
            |p| p.get("importId").and_then(Value::as_str) == Some(import.as_str()),
            Duration::from_secs(600),
        )?;
        let results = done.get("itemTypeResults").and_then(Value::as_array).cloned().unwrap_or_default();
        let sessions = results.iter().find(|r| r.get("itemType").and_then(Value::as_str) == Some("SESSIONS"));
        let list = |key: &str| sessions.and_then(|s| s.get(key)).and_then(Value::as_array).cloned().unwrap_or_default();
        let (taken, refused) = (list("successes"), list("failures"));
        let records = imported(&self.codex_home);
        Ok(feeds
            .iter()
            .map(|feed| {
                let path = feed.path.to_string_lossy().into_owned();
                // The path as it stands inside JSON text, quotes left off.
                let quoted = serde_json::to_string(&path).unwrap_or_default();
                let needle = quoted.trim_matches('"').to_string();
                let mentions = |entry: &Value| entry.to_string().contains(&needle);
                if taken.iter().any(mentions) {
                    let real = fs::canonicalize(&feed.path).ok().map(|p| p.to_string_lossy().into_owned());
                    match records.get(&path).or_else(|| real.and_then(|r| records.get(&r))) {
                        Some(thread) => Imported::Thread(thread.clone()),
                        None => Imported::Failed("Codex took it but did not record which thread".into()),
                    }
                } else if let Some(entry) = refused.iter().find(|e| mentions(e)) {
                    Imported::Failed(entry.get("message").and_then(Value::as_str).unwrap_or("refused").to_string())
                } else {
                    Imported::Declined
                }
            })
            .collect())
    }
}

/// Codex's record of the transcripts its importer took: path to thread.
fn imported(codex_home: &Path) -> BTreeMap<String, String> {
    let path = codex_home.join("external_agent_session_imports.json");
    let Ok(value) = fsx::read_json(&path, 256 << 20) else { return BTreeMap::new() };
    value
        .get("records")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|r| Some((r.get("source_path")?.as_str()?.to_string(), r.get("imported_thread_id")?.as_str()?.to_string())))
        .collect()
}

// ------------------------------------------------------------------------------------ Claude

#[derive(Clone, Debug)]
struct Transcript {
    id: String,
    path: PathBuf,
}

struct ClaudeSide {
    /// The transcripts in use, by id.
    now: BTreeMap<String, Transcript>,
    /// A transcript Desktop moved on from, and the one it went on in.
    moved: HashMap<String, String>,
    titles: HashMap<String, String>,
}

impl ClaudeSide {
    fn read(ctx: &Ctx) -> ClaudeSide {
        let mut moved = HashMap::new();
        let mut titles = HashMap::new();
        for part in scan::discover(ctx, Surface::Code) {
            for record in scan::scan_partition(ctx, &part).records.values() {
                let Some(data) = record.data.as_deref() else { continue };
                let Some(current) = data.get("cliSessionId").and_then(Value::as_str) else { continue };
                if let Some(title) = data.get("title").and_then(Value::as_str) {
                    titles.insert(current.to_string(), title.to_string());
                }
                for prior in data.get("priorCliSessionIds").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str) {
                    if prior != current {
                        moved.insert(prior.to_string(), current.to_string());
                    }
                }
            }
        }
        let mut now = BTreeMap::new();
        for root in &ctx.paths.projects {
            for (id, path, _, _) in terminal::transcripts_in(root, &ctx.paths.home) {
                if !moved.contains_key(&id) {
                    now.entry(id.clone()).or_insert(Transcript { id, path });
                }
            }
        }
        ClaudeSide { now, moved, titles }
    }

    /// Where a transcript Desktop moved on from went on.
    fn follow(&self, id: &str) -> Option<String> {
        let mut at = id.to_string();
        for _ in 0..100 {
            at = self.moved.get(&at)?.clone();
            if self.now.contains_key(&at) {
                return Some(at);
            }
        }
        None
    }
}

/// The working folder a transcript gives, from its first lines.
fn cwd_of(path: &Path) -> Option<String> {
    let file = File::open(path).ok()?;
    for line in BufReader::new(file.take(8 << 20)).lines().map_while(std::result::Result::ok) {
        if !line.contains("\"cwd\"") {
            continue;
        }
        if let Some(cwd) = serde_json::from_str::<Value>(&line).ok().and_then(|v| v.get("cwd")?.as_str().map(str::to_string)) {
            return Some(cwd);
        }
    }
    None
}

fn feed_name(path: &Path, id: &str, generation: usize) -> String {
    let folder = path.parent().and_then(Path::file_name).map(|f| f.to_string_lossy().into_owned()).unwrap_or_else(|| "claude".into());
    let folder = if generation == 0 { folder } else { format!("{folder}~{generation}") };
    format!("{folder}/{id}.jsonl")
}

/// Clone `src` to `dst` in one step: the importer never sees half a file.
fn clone_into(src: &Path, dst: &Path) -> Result<()> {
    let folder = dst.parent().context("a clone needs a folder")?;
    fsx::create_private_dir_all(folder)?;
    let name = dst.file_name().context("a clone needs a name")?.to_string_lossy().into_owned();
    let tmp = folder.join(format!(".{name}.tmp"));
    let _ = fs::remove_file(&tmp);
    fsx::clone_file(src, &tmp)?;
    fs::rename(&tmp, dst)?;
    Ok(())
}

const CLONE_PREFIX: &str = "cc-same-db-";

/// Clones left behind by a run that was killed. Such a database can hold a tool's sign-in, as Cursor's
/// does, so it does not stay. One this new may be another run's.
fn clear_old_clones() {
    let long_ago = Duration::from_secs(15 * 60);
    for entry in fs::read_dir(std::env::temp_dir()).into_iter().flatten().flatten() {
        let old = fs::symlink_metadata(entry.path())
            .is_ok_and(|md| md.is_dir() && md.modified().ok().and_then(|at| at.elapsed().ok()).is_some_and(|age| age > long_ago));
        if old && entry.file_name().to_string_lossy().starts_with(CLONE_PREFIX) {
            let _ = fs::remove_dir_all(entry.path());
        }
    }
}

/// A database another tool keeps, opened from a clone in a folder of our own. Opening it in place,
/// even to read, can leave `-wal` and `-shm` files in the tool's folder and wait on its lock.
struct ClonedDb {
    pub db: Db,
    _folder: tempfile::TempDir,
}

fn open_clone(path: &Path) -> Result<ClonedDb> {
    clear_old_clones();
    let folder = tempfile::Builder::new().prefix(CLONE_PREFIX).tempdir()?;
    let copy = folder.path().join("copy.db");
    fsx::clone_file(path, &copy)?;
    let mut wal = path.as_os_str().to_owned();
    wal.push("-wal");
    if Path::new(&wal).is_file() {
        // What the tool has not written into the main file yet.
        fsx::clone_file(Path::new(&wal), &folder.path().join("copy.db-wal"))?;
    }
    Ok(ClonedDb { db: Db::open_read_only(&copy)?, _folder: folder })
}

// ------------------------------------------------------------------------------------ Codex to Claude

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Role {
    User,
    Assistant,
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Part {
    Text(String),
    ToolCall { name: String, input: String },
    ToolResult { output: String, is_error: bool },
    Image,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct Thread {
    id: String,
    cwd: String,
    name: Option<String>,
    preview: Option<String>,
    /// Unix milliseconds.
    updated_ms: i64,
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct Turn {
    id: String,
    /// Done, failed or stopped; one still going is left for later.
    finished: bool,
    at_ms: Option<i64>,
    messages: Vec<(Role, Vec<Part>)>,
}

fn thread_of(value: &Value) -> Option<Thread> {
    let source = value.get("source");
    let sub_agent = source.and_then(Value::as_object).is_some_and(|s| s.contains_key("subAgent"))
        || value.get("parentThreadId").is_some_and(|p| !p.is_null())
        || value.get("ephemeral").and_then(Value::as_bool) == Some(true);
    if sub_agent {
        return None;
    }
    let text = |key: &str| value.get(key).and_then(Value::as_str).map(str::trim).filter(|t| !t.is_empty()).map(str::to_string);
    Some(Thread {
        id: value.get("id")?.as_str()?.to_string(),
        cwd: value.get("cwd").and_then(Value::as_str).unwrap_or_default().to_string(),
        name: text("name"),
        preview: text("preview"),
        updated_ms: value.get("updatedAt").and_then(Value::as_i64).unwrap_or(0) * 1000,
    })
}

fn clip_json(value: &Value) -> String {
    match value {
        Value::Null => String::new(),
        Value::String(s) => s.clone(),
        other => other.to_string(),
    }
}

/// A Codex turn as messages: the prompt, and everything Codex did and said after it.
fn turn_of(value: &Value) -> Turn {
    let mut messages: Vec<(Role, Vec<Part>)> = Vec::new();
    let mut push = |role: Role, part: Part| match messages.last_mut() {
        Some((last, parts)) if *last == role => parts.push(part),
        _ => messages.push((role, vec![part])),
    };
    for item in value.get("items").and_then(Value::as_array).into_iter().flatten() {
        let text = |key: &str| item.get(key).and_then(Value::as_str).unwrap_or_default().to_string();
        match item.get("type").and_then(Value::as_str).unwrap_or_default() {
            "userMessage" => {
                for input in item.get("content").and_then(Value::as_array).into_iter().flatten() {
                    match input.get("type").and_then(Value::as_str) {
                        Some("text") => push(Role::User, Part::Text(input.get("text").and_then(Value::as_str).unwrap_or_default().into())),
                        Some("image" | "localImage") => push(Role::User, Part::Image),
                        _ => {}
                    }
                }
            }
            "agentMessage" => push(Role::Assistant, Part::Text(text("text"))),
            "plan" => push(Role::Assistant, Part::Text(text("text"))),
            "reasoning" => {}
            "commandExecution" => {
                push(Role::Assistant, Part::ToolCall { name: "shell".into(), input: text("command") });
                let failed = item.get("exitCode").and_then(Value::as_i64).is_some_and(|c| c != 0);
                push(Role::Assistant, Part::ToolResult { output: text("aggregatedOutput"), is_error: failed });
            }
            "fileChange" => {
                let changes: Vec<String> = item
                    .get("changes")
                    .and_then(Value::as_array)
                    .into_iter()
                    .flatten()
                    .map(|c| {
                        let kind = c.get("kind").map(clip_json).unwrap_or_default();
                        format!("{kind} {}", c.get("path").and_then(Value::as_str).unwrap_or_default())
                    })
                    .collect();
                push(Role::Assistant, Part::ToolCall { name: "apply_patch".into(), input: changes.join("\n") });
            }
            "mcpToolCall" => {
                let name = format!("{}.{}", text("server"), text("tool"));
                push(Role::Assistant, Part::ToolCall { name, input: clip_json(&item["arguments"]) });
                let failed = !item["error"].is_null();
                let output = if failed { clip_json(&item["error"]) } else { clip_json(&item["result"]) };
                push(Role::Assistant, Part::ToolResult { output, is_error: failed });
            }
            "dynamicToolCall" => {
                push(Role::Assistant, Part::ToolCall { name: text("tool"), input: clip_json(&item["arguments"]) });
                let failed = item.get("success").and_then(Value::as_bool) == Some(false);
                push(Role::Assistant, Part::ToolResult { output: clip_json(&item["contentItems"]), is_error: failed });
            }
            "webSearch" => push(Role::Assistant, Part::ToolCall { name: "web_search".into(), input: text("query") }),
            "functionCallOutput" => push(Role::Assistant, Part::ToolResult { output: clip_json(&item["output"]), is_error: false }),
            "imageView" | "imageGeneration" => push(Role::Assistant, Part::Image),
            _ => {}
        }
    }
    let status = value.get("status").and_then(Value::as_str).unwrap_or("completed");
    Turn {
        id: value.get("id").and_then(Value::as_str).unwrap_or_default().to_string(),
        finished: status != "inProgress",
        at_ms: value.get("startedAt").and_then(Value::as_i64).map(|s| s * 1000),
        messages,
    }
}


/// A title from Codex's preview of a thread (its first prompt): blocks a tool put around the prompt for
/// itself (`<system-reminder>…</system-reminder>` and the like) are left out, other tags lose only their
/// markup (`<pasted_content id="…">` keeps what was pasted), and it goes on one line.
fn clean_title(preview: &str) -> Option<String> {
    const DROP: [&str; 6] =
        ["system-reminder", "local-command-caveat", "local-command-stdout", "command-name", "command-message", "command-args"];
    let mut text = preview.to_string();
    for tag in DROP {
        let open = format!("<{tag}");
        let close = format!("</{tag}>");
        while let Some(start) = text.find(&open) {
            match text[start..].find(&close) {
                Some(len) => text.replace_range(start..start + len + close.len(), " "),
                None => break,
            }
        }
    }
    let looks_like_tag = |inner: &str| {
        let name = inner.trim_start_matches('/').split_whitespace().next().unwrap_or("");
        inner.starts_with(|c: char| c.is_ascii_alphabetic() || c == '/')
            && name.starts_with(|c: char| c.is_ascii_alphabetic())
            && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
    };
    let mut out = String::new();
    let mut rest = text.as_str();
    while let Some(at) = rest.find('<') {
        out.push_str(&rest[..at]);
        let after = &rest[at..];
        match after.find('>') {
            Some(end) if looks_like_tag(&after[1..end]) => {
                out.push(' ');
                rest = &after[end + 1..];
            }
            _ => {
                out.push('<');
                rest = &after[1..];
            }
        }
    }
    out.push_str(rest);
    let line: String = out.split_whitespace().collect::<Vec<_>>().join(" ");
    if line.is_empty() {
        return None;
    }
    Some(match line.char_indices().nth(120) {
        Some((at, _)) => format!("{}…", &line[..at]),
        None => line,
    })
}

/// The id a Codex thread gets in Claude Code, the same every time, so carrying it twice finds one file.
fn carried_id(thread: &str) -> String {
    derived_id(&format!("Codex:{thread}"))
}

/// A version 4 shaped UUID derived from `name`: the same name gives the same id every time.
pub(crate) fn derived_id(name: &str) -> String {
    fn fnv(seed: u64, text: &str) -> u64 {
        text.bytes().fold(seed, |h, b| (h ^ u64::from(b)).wrapping_mul(0x0000_0100_0000_01b3))
    }
    let (a, b) = (fnv(0xcbf2_9ce4_8422_2325, name), fnv(0x8422_2325_cbf2_9ce4, name));
    format!(
        "{:08x}-{:04x}-4{:03x}-8{:03x}-{:012x}",
        (a >> 32) as u32,
        (a >> 16) as u16,
        a & 0xfff,
        (b >> 48) & 0xfff,
        b & 0xffff_ffff_ffff
    )
}

/// The folder Claude Code keeps a working folder's transcripts in: every UTF-16 unit that is not an
/// ASCII letter or digit becomes `-`, and a name past 200 characters is cut and given a hash of the path.
pub(crate) fn project_folder(cwd: &str) -> String {
    let name: String = cwd
        .encode_utf16()
        .map(|unit| match u8::try_from(unit) {
            Ok(byte) if byte.is_ascii_alphanumeric() => byte as char,
            _ => '-',
        })
        .collect();
    if name.len() <= MAX_FOLDER_NAME {
        return name;
    }
    format!("{}-{}", &name[..MAX_FOLDER_NAME], path_hash(cwd))
}

/// JavaScript's `(h << 5) - h + unit | 0` over the path, in base 36.
fn path_hash(path: &str) -> String {
    let hash = path.encode_utf16().fold(0i32, |h, unit| h.wrapping_shl(5).wrapping_sub(h).wrapping_add(i32::from(unit)));
    let mut left = hash.unsigned_abs();
    let mut digits = Vec::new();
    loop {
        digits.push(char::from_digit(left % 36, 36).unwrap_or('0'));
        left /= 36;
        if left == 0 {
            break;
        }
    }
    digits.iter().rev().collect()
}

/// A message as text: Claude cannot rerun another tool's calls, and an unknown call in its history
/// would be refused, so what they did is written out.
fn carried_text(parts: &[Part]) -> String {
    let clip = |text: &str| match text.char_indices().nth(MAX_CARRIED_OUTPUT) {
        Some((at, _)) => format!("{}\n… ({})", &text[..at], say("kısaltıldı", "cut")),
        None => text.to_string(),
    };
    let mut out: Vec<String> = Vec::new();
    for part in parts {
        match part {
            Part::Text(text) => out.push(text.clone()),
            Part::ToolCall { name, input } => out.push(format!("[{}: {name}]\n{}", say("Araç çağrısı", "Tool call"), clip(input))),
            Part::ToolResult { output, is_error } => {
                let label = if *is_error { say("Araç hatası", "Tool error") } else { say("Araç çıktısı", "Tool output") };
                out.push(format!("[{label}]\n{}", clip(output)));
            }
            Part::Image => out.push(say("[görsel]", "[image]").to_string()),
        }
    }
    out.join("\n\n")
}

fn iso(ms: Option<i64>) -> String {
    use chrono::TimeZone as _;
    let t = ms.and_then(|ms| chrono::Utc.timestamp_millis_opt(ms).single()).unwrap_or_else(chrono::Utc::now);
    t.format("%Y-%m-%dT%H:%M:%S%.3fZ").to_string()
}

/// Codex's turns as lines for a Claude transcript: each message once, under a key of its own
/// (`<turn>:<n>`), so a line written once already is known again.
fn rows_of(turns: &[Turn]) -> Vec<(String, Role, Option<i64>, String)> {
    let mut rows: Vec<(String, Role, Option<i64>, String)> = Vec::new();
    for turn in turns {
        for (n, (role, parts)) in turn.messages.iter().enumerate() {
            let text = carried_text(parts).trim().to_string();
            if text.is_empty() {
                continue;
            }
            match rows.last_mut() {
                Some(last) if last.1 == *role => {
                    last.3.push_str("\n\n");
                    last.3.push_str(&text);
                }
                _ => rows.push((format!("{}:{n}", turn.id), *role, turn.at_ms, text)),
            }
        }
    }
    rows
}

#[allow(clippy::too_many_arguments)]
fn transcript_line(
    kind: &str,
    uuid: &str,
    parent: Option<&str>,
    id: &str,
    cwd: &str,
    at_ms: Option<i64>,
    message: Value,
    from: &str,
) -> String {
    json!({
        "parentUuid": parent,
        "isSidechain": false,
        "userType": "external",
        // Claude Code deletes old transcripts of the terminal; Desktop's it keeps.
        "entrypoint": "claude-desktop",
        "cwd": cwd,
        "sessionId": id,
        "version": "2.1.0",
        "type": kind,
        "message": message,
        "uuid": uuid,
        "timestamp": iso(at_ms),
        "carriedFrom": from,
    })
    .to_string()
}

/// Lines that carry the transcript `id` on from the line `parent`.
fn carried_lines(id: &str, cwd: &str, parent: Option<&str>, rows: &[(String, Role, Option<i64>, String)]) -> Vec<String> {
    lines_from("codex", id, cwd, parent, rows)
}

/// The same for a conversation carried from elsewhere (`from` names it in each line and as the model).
pub(crate) fn lines_from(
    from: &str,
    id: &str,
    cwd: &str,
    parent: Option<&str>,
    rows: &[(String, Role, Option<i64>, String)],
) -> Vec<String> {
    let mut lines = Vec::new();
    let mut parent = parent.map(str::to_string);
    for (key, role, at, text) in rows {
        let uuid = carried_line_id(id, key);
        let line = match role {
            Role::User => {
                transcript_line("user", &uuid, parent.as_deref(), id, cwd, *at, json!({ "role": "user", "content": text }), from)
            }
            Role::Assistant => {
                let message = json!({
                    "id": format!("msg_{}", uuid.replace('-', "")),
                    "type": "message",
                    "role": "assistant",
                    "model": from,
                    "content": [{ "type": "text", "text": text }],
                    "stop_reason": "end_turn",
                    "stop_sequence": null,
                    "usage": { "input_tokens": 0, "output_tokens": 0 },
                });
                transcript_line("assistant", &uuid, parent.as_deref(), id, cwd, *at, message, from)
            }
        };
        lines.push(line);
        parent = Some(uuid);
    }
    lines
}

fn carried_line_id(id: &str, key: &str) -> String {
    carried_id(&format!("{id}:{key}"))
}

/// The end of a file, whole lines only, reaching back at least `span` bytes.
fn tail(path: &Path, span: u64) -> Result<(Vec<String>, bool)> {
    let mut file = File::open(path)?;
    let len = file.metadata()?.len();
    let start = len.saturating_sub(span);
    file.seek(SeekFrom::Start(start))?;
    let mut bytes = Vec::new();
    file.take(len - start).read_to_end(&mut bytes)?;
    let text = String::from_utf8_lossy(&bytes);
    let mut lines: Vec<String> = text.split('\n').map(str::to_string).collect();
    if start > 0 && !lines.is_empty() {
        lines.remove(0);
    }
    Ok((lines, start == 0))
}

/// The last line of a transcript that takes part in its chain: what comes next hangs from it.
fn last_link(path: &Path) -> Result<Option<String>> {
    Ok(last_link_line(path)?.and_then(|line| line.get("uuid")?.as_str().map(str::to_string)))
}

/// That line, whole.
fn last_link_line(path: &Path) -> Result<Option<Value>> {
    let mut span = 1u64 << 20;
    loop {
        let (lines, whole) = tail(path, span)?;
        for line in lines.iter().rev() {
            let Ok(value) = serde_json::from_str::<Value>(line.trim()) else { continue };
            let kind = value.get("type").and_then(Value::as_str).unwrap_or_default();
            if value.get("isSidechain").and_then(Value::as_bool) == Some(true) {
                continue;
            }
            if matches!(kind, "user" | "assistant" | "system" | "attachment") && value.get("uuid").and_then(Value::as_str).is_some() {
                return Ok(Some(value));
            }
        }
        if whole {
            return Ok(None);
        }
        span = span.saturating_mul(8);
    }
}

/// Whether the last line of a transcript's chain is one carried from Codex: nothing was said in Claude
/// after it. Its time alone does not tell, as listing a transcript in an account moves that on.
fn ends_with_carried(path: &Path) -> bool {
    last_link_line(path).ok().flatten().is_some_and(|line| line.get("carriedFrom").and_then(Value::as_str) == Some("codex"))
}

/// Whether the last line of a transcript's chain was said after `at` (seconds since 1970), with the
/// same second of slack. One whose time cannot be read counts as said after it.
fn said_after(path: &Path, at: i64) -> bool {
    let said = last_link_line(path).ok().flatten().and_then(|line| crate::transcript::parse_time(line.get("timestamp")?.as_str()?));
    said.is_none_or(|ms| ms > (at + 1) * 1000)
}

fn ends_with_newline(path: &Path) -> Result<bool> {
    let mut file = File::open(path)?;
    let len = file.metadata()?.len();
    if len == 0 {
        return Ok(true);
    }
    file.seek(SeekFrom::Start(len - 1))?;
    let mut last = [0u8; 1];
    file.read_exact(&mut last)?;
    Ok(last[0] == b'\n')
}

/// Keep a copy of a transcript before adding to it.
fn keep_copy(paths: &Paths, path: &Path, id: &str) -> Result<()> {
    let now = chrono::Local::now();
    let folder = dir(paths).join("copies").join(now.format("%Y-%m-%d").to_string());
    fsx::create_private_dir_all(&folder)?;
    fsx::clone_file(path, &fsx::unique_path(folder.join(format!("{id}-{}.jsonl", now.format("%H%M%S")))))?;
    Ok(())
}

/// What was carried of each thread: its transcript, its turns, and how new the thread was then.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct CarriedThread {
    transcript: String,
    turns: Vec<String>,
    updated_ms: i64,
    /// When it was last written into Claude, seconds since 1970.
    carried_at: i64,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Carried {
    threads: BTreeMap<String, CarriedThread>,
}

fn carried_file(paths: &Paths) -> PathBuf {
    dir(paths).join("carried.json")
}

fn load_carried(paths: &Paths) -> Carried {
    let path = carried_file(paths);
    let Ok(bytes) = fs::read(&path) else { return Carried::default() };
    match serde_json::from_slice(&bytes) {
        Ok(carried) => carried,
        Err(_) => {
            // What cannot be read is set aside, not written over by the next save.
            let aside = path.with_file_name(format!("carried.json.unreadable-{}", fsx::now_secs() as i64));
            let _ = fs::rename(&path, fsx::unique_path(aside));
            Carried::default()
        }
    }
}

fn save_carried(paths: &Paths, carried: &Carried) -> Result<()> {
    fsx::create_private_dir_all(&dir(paths))?;
    fsx::atomic_write(&carried_file(paths), &serde_json::to_vec_pretty(carried)?, None, false)?;
    Ok(())
}

/// A Codex conversation, and where it stands in Claude.
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CodexThread {
    pub id: String,
    pub title: Option<String>,
    pub cwd: String,
    pub updated_ms: i64,
    /// The Claude transcript it becomes: the same id every time.
    pub transcript: String,
    /// That transcript is on this Mac.
    pub in_claude: bool,
    /// Codex has more of it than was carried.
    pub behind: bool,
    /// The account folders that list it.
    pub listed_in: Vec<String>,
}

/// Where each transcript is listed: transcript id to (account folder, session id) pairs.
fn listings(ctx: &Ctx) -> HashMap<String, Vec<(String, String)>> {
    let mut out: HashMap<String, Vec<(String, String)>> = HashMap::new();
    for part in scan::discover(ctx, Surface::Code) {
        let key = part.key();
        for (uuid, record) in scan::scan_partition(ctx, &part).records {
            let mut ids = record.data.as_deref().map(crate::model::transcript_ids).unwrap_or_default();
            ids.insert(uuid.clone());
            for id in ids {
                let found = out.entry(id).or_default();
                if !found.iter().any(|(k, _)| *k == key) {
                    found.push((key.clone(), uuid.clone()));
                }
            }
        }
    }
    out
}

/// The Claude transcripts Codex's importer made threads of, thread to (transcript, when), the
/// newest import of each.
fn origins(paths: &Paths) -> HashMap<String, (String, i64)> {
    let mut out: HashMap<String, (String, i64)> = HashMap::new();
    for (source, thread, at) in import_records(paths) {
        let path = PathBuf::from(&source);
        if path.extension().and_then(|e| e.to_str()) != Some("jsonl") {
            continue;
        }
        let Some(id) = path.file_stem().map(|s| s.to_string_lossy().into_owned()) else { continue };
        if out.get(&thread).is_none_or(|(_, known)| *known < at) {
            out.insert(thread, (id, at));
        }
    }
    out
}

/// Where a Codex thread stands in Claude: the transcript it is in, whether Codex has more of it, and
/// whether it is there at all. A thread written into Claude goes by that transcript; one Codex made
/// from a Claude transcript, by the transcript it came from.
struct Standing {
    transcript: String,
    in_claude: bool,
    behind: bool,
    /// It came from that Claude transcript and Codex has nothing more: no new transcript is needed.
    original: bool,
}

/// A thread Codex made from a Claude transcript and did not go on with has the import's time in its
/// list, to the second; anything said in Codex after that moves it on.
const IMPORT_SLACK_MS: i64 = 2_000;

fn standing(thread: &Thread, carried: &Carried, origins: &HashMap<String, (String, i64)>, on_disk: &BTreeMap<String, PathBuf>) -> Standing {
    let own = carried_id(&thread.id);
    if on_disk.contains_key(&own) {
        let behind = carried.threads.get(&thread.id).is_some_and(|c| c.updated_ms < thread.updated_ms);
        return Standing { transcript: own, in_claude: true, behind, original: false };
    }
    if let Some((origin, at)) = origins.get(&thread.id).filter(|(origin, _)| on_disk.contains_key(origin)) {
        let behind = thread.updated_ms > at * 1000 + IMPORT_SLACK_MS;
        return Standing { transcript: origin.clone(), in_claude: true, behind, original: !behind };
    }
    Standing { transcript: own, in_claude: false, behind: false, original: false }
}

fn transcripts_on_disk(paths: &Paths) -> BTreeMap<String, PathBuf> {
    let mut out = BTreeMap::new();
    for root in &paths.projects {
        for (id, path, _, _) in terminal::transcripts_in(root, &paths.home) {
            out.entry(id).or_insert(path);
        }
    }
    out
}

/// The conversations in Codex, newest first, and how each stands in Claude. Codex is started.
pub fn threads(ctx: &Ctx) -> Result<Vec<CodexThread>> {
    let paths = &ctx.paths;
    let program = program(paths).ok_or_else(|| anyhow!(say("Codex bulunamadı", "Codex was not found")))?;
    let mut codex = AppServer::start(&program, paths)?;
    let found = codex.threads()?;
    let carried = load_carried(paths);
    let from = origins(paths);
    let on_disk = transcripts_on_disk(paths);
    let listed = listings(ctx);
    let mut out: Vec<CodexThread> = found
        .into_iter()
        .map(|thread| {
            let at = standing(&thread, &carried, &from, &on_disk);
            CodexThread {
                title: thread.name.clone().or_else(|| thread.preview.as_deref().and_then(clean_title)),
                cwd: thread.cwd.clone(),
                updated_ms: thread.updated_ms,
                listed_in: listed.get(&at.transcript).map(|l| l.iter().map(|(k, _)| k.clone()).collect()).unwrap_or_default(),
                transcript: at.transcript,
                in_claude: at.in_claude,
                behind: at.behind,
                id: thread.id,
            }
        })
        .collect();
    out.sort_by_key(|t| std::cmp::Reverse(t.updated_ms));
    Ok(out)
}

/// What `take` did with each Codex thread.
#[derive(Clone, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Taken {
    /// Thread -> the Claude transcript it is in now.
    pub taken: BTreeMap<String, String>,
    /// Thread -> why it was not.
    pub failed: BTreeMap<String, String>,
    /// Listing the transcripts in the account, when one was named.
    pub adopted: Option<terminal::Adopted>,
}

/// Write a thread as its Claude transcript, or add what Codex said since to the one written before.
fn carry(ctx: &Ctx, carried: &mut Carried, on_disk: &BTreeMap<String, PathBuf>, thread: &Thread, turns: &[Turn]) -> Result<String> {
    let paths = &ctx.paths;
    let id = carried_id(&thread.id);
    let finished: Vec<Turn> = turns.iter().filter(|t| t.finished).cloned().collect();
    let record = carried.threads.get(&thread.id).cloned();
    if let Some(path) = on_disk.get(&id) {
        // Written before: only turns not carried yet go at its end. With no record of what was
        // carried (an earlier version wrote it), it is left as it is.
        let Some(record) = record else { return Ok(id) };
        let new: Vec<Turn> = finished.iter().filter(|t| !record.turns.contains(&t.id)).cloned().collect();
        let mut rows = rows_of(&new);
        if let Some(first) = rows.iter_mut().find(|r| r.1 == Role::User) {
            first.3 = format!("{}\n\n{}", say("[Bundan sonrası Codex'te yazıldı.]", "[What follows was written in Codex.]"), first.3);
        }
        if !rows.is_empty() {
            // A Claude Code that has it open would carry on from its own last line and leave these aside.
            let open = paths.projects.iter().flat_map(|root| crate::live::read(root)).any(|s| s.session_id == id);
            if open {
                bail!(say(
                    "Bu konuşma şu an Claude Code'da açık; kapatıp yeniden aktar",
                    "This conversation is open in Claude Code right now; close it and copy again"
                ));
            }
            let cwd = cwd_of(path).unwrap_or_else(|| thread.cwd.clone());
            let _lock = Lock::acquire(ctx, Duration::from_secs(60))?;
            keep_copy(paths, path, &id)?;
            let parent = last_link(path)?;
            let lines = carried_lines(&id, &cwd, parent.as_deref(), &rows);
            let mut body = if ends_with_newline(path)? { String::new() } else { "\n".to_string() };
            body.push_str(&lines.join("\n"));
            body.push('\n');
            let mut file = OpenOptions::new().append(true).open(path)?;
            file.write_all(body.as_bytes())?;
            file.sync_all()?;
            let last = carried_line_id(&id, &rows.last().expect("rows").0);
            if last_link(path)?.as_deref() != Some(last.as_str()) {
                bail!("what was added to {} does not read back", path.display());
            }
        }
        let mut record = record;
        record.turns.extend(new.iter().map(|t| t.id.clone()));
        record.updated_ms = record.updated_ms.max(thread.updated_ms);
        if !new.is_empty() {
            record.carried_at = fsx::now_secs() as i64;
        }
        carried.threads.insert(thread.id.clone(), record);
        return Ok(id);
    }
    if thread.cwd.is_empty() {
        bail!(say("Konuşmanın klasörü bilinmiyor", "The conversation's folder is not known"));
    }
    let mut rows = rows_of(&finished);
    if rows.is_empty() {
        bail!(say("Konuşmada aktarılacak mesaj yok", "The conversation has no messages to carry"));
    }
    // The history has to start with a prompt, and says where it came from.
    let note = say(
        "[Bu konuşma Codex'ten aktarıldı. Geçmişteki araç çağrıları düz metindir.]",
        "[This conversation was carried over from Codex. The tool calls in its history are plain text.]",
    );
    match rows.first_mut() {
        Some(first) if first.1 == Role::User => first.3 = format!("{note}\n\n{}", first.3),
        _ => {
            let at = rows.first().and_then(|r| r.2);
            rows.insert(0, ("note".into(), Role::User, at, note.to_string()));
        }
    }
    let root = paths.projects.first().context("no projects folder")?;
    let path = root.join(project_folder(&thread.cwd)).join(format!("{id}.jsonl"));
    fsx::create_private_dir_all(path.parent().context("no folder")?)?;
    let mut lines = carried_lines(&id, &thread.cwd, None, &rows);
    // The title the list shows: a preview is the first prompt, with what a tool put around it.
    if let Some(title) = thread.name.clone().or_else(|| thread.preview.as_deref().and_then(clean_title)) {
        lines.push(json!({ "type": "custom-title", "customTitle": title, "sessionId": id }).to_string());
    }
    let body = lines.join("\n") + "\n";
    if fsx::atomic_write(&path, body.as_bytes(), None, true)? {
        // Every line has to read back.
        let back = fs::read_to_string(&path)?;
        let said = back
            .lines()
            .filter_map(|l| serde_json::from_str::<Value>(l).ok())
            .filter(|v| matches!(v.get("type").and_then(Value::as_str), Some("user" | "assistant")))
            .count();
        if said != rows.len() {
            fs::remove_file(&path)?;
            bail!("what was written to {} does not read back", path.display());
        }
    }
    carried.threads.insert(
        thread.id.clone(),
        CarriedThread {
            transcript: id.clone(),
            turns: finished.iter().map(|t| t.id.clone()).collect(),
            updated_ms: thread.updated_ms,
            carried_at: fsx::now_secs() as i64,
        },
    );
    Ok(id)
}

/// List transcripts in the account folder `to`: one another account lists goes over with its record,
/// as a copy between accounts does; one no account lists is adopted, as Claude adopts a terminal
/// session. One `to` lists already stays as it is.
fn list_in(ctx: &Ctx, to: &str, transcripts: &[String]) -> Result<terminal::Adopted> {
    let listed = listings(ctx);
    let target = crate::sessions::find_partition(ctx, to)?.key();
    let mut out = terminal::Adopted::default();
    let mut copies: BTreeMap<String, Vec<String>> = BTreeMap::new();
    let mut adopt = Vec::new();
    for transcript in transcripts {
        let places = listed.get(transcript).cloned().unwrap_or_default();
        if places.iter().any(|(key, _)| *key == target) {
            out.not_added.insert(transcript.clone(), terminal::NotAdded::AlreadyThere);
        } else if let Some((key, stem)) = places.first() {
            copies.entry(key.clone()).or_default().push(stem.clone());
        } else {
            adopt.push(transcript.clone());
        }
    }
    for (from, stems) in copies {
        let (plan, outcome) = crate::sessions::copy(ctx, &from, to, &stems, &[])?;
        out.added.extend(crate::sessions::written_sessions(&outcome));
        out.errors.extend(outcome.errors);
        // What the copy passed over is not listed in the account either: it is told, not left out.
        out.errors.extend(
            plan.skipped
                .iter()
                .filter(|s| s.why != crate::sessions::Skip::Same)
                .map(|s| format!("{}: not listed in {to} ({:?})", s.session, s.why)),
        );
    }
    if !adopt.is_empty() {
        let adopted = terminal::adopt(ctx, to, &adopt)?;
        out.added.extend(adopted.added);
        out.not_added.extend(adopted.not_added);
        out.errors.extend(adopted.errors);
    }
    Ok(out)
}

/// Write these Codex threads as Claude Code transcripts and, when `to` names an account folder, list
/// them there. One way: what is said in Claude afterwards stays there. Codex is started.
pub fn take(ctx: &Ctx, ids: &[String], to: Option<&str>) -> Result<Taken> {
    let paths = &ctx.paths;
    if let Some(to) = to {
        crate::sessions::find_partition(ctx, to)?;
    }
    let program = program(paths).ok_or_else(|| anyhow!(say("Codex bulunamadı", "Codex was not found")))?;
    // One run at a time reads what was carried, adds to transcripts and saves it, as `send` goes: two
    // would add the same turns twice, and the one saving last would lose what the other carried.
    fsx::create_private_dir_all(&dir(paths))?;
    let _lock = Lock::acquire_at(&dir(paths).join("lock"), Duration::from_secs(10))?;
    let mut codex = AppServer::start(&program, paths)?;
    // A thread read with its turns can give an older time than its list does: how new a thread is
    // goes by the list, as `threads` reads it.
    let listed: HashMap<String, i64> = codex.threads()?.into_iter().map(|t| (t.id, t.updated_ms)).collect();
    let mut carried = load_carried(paths);
    let from = origins(paths);
    let mut out = Taken::default();
    for id in ids {
        let on_disk = transcripts_on_disk(paths);
        let result = codex.read(id).and_then(|(mut thread, turns)| {
            thread.updated_ms = thread.updated_ms.max(listed.get(id).copied().unwrap_or(0));
            let at = standing(&thread, &carried, &from, &on_disk);
            if at.original {
                // Codex made it from a Claude transcript and has nothing more: that transcript is the one.
                return Ok(at.transcript);
            }
            carry(ctx, &mut carried, &on_disk, &thread, &turns)
        });
        match result {
            Ok(transcript) => {
                out.taken.insert(id.clone(), transcript);
            }
            Err(e) => {
                out.failed.insert(id.clone(), format!("{e:#}"));
            }
        }
    }
    save_carried(paths, &carried)?;
    if let Some(to) = to {
        let transcripts: Vec<String> = out.taken.values().cloned().collect();
        if !transcripts.is_empty() {
            out.adopted = Some(list_in(ctx, to, &transcripts)?);
        }
    }
    ctx.log(format!("codex: {} thread(s) carried into Claude, {} not", out.taken.len(), out.failed.len()));
    Ok(out)
}

// ------------------------------------------------------------------------------------ accounts

/// An account signed in to Codex. Codex keeps several and can make another one the active one
/// without signing out or in (`accountSession/list`, `accountSession/switch`).
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct CodexAccount {
    pub session_id: String,
    pub email: Option<String>,
    pub name: Option<String>,
    pub active: bool,
    /// The workspace a switch selects: the one chosen there before, or the first.
    pub workspace: Option<String>,
}

fn accounts_of(answer: &Value) -> Vec<CodexAccount> {
    answer
        .get("sessions")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|s| {
            let text = |key: &str| s.get(key).and_then(Value::as_str).filter(|v| !v.is_empty()).map(str::to_string);
            let workspace = text("selectedWorkspaceAccountId").or_else(|| {
                s.get("workspaces")?.as_array()?.first()?.get("accountId")?.as_str().map(str::to_string)
            });
            Some(CodexAccount {
                session_id: text("sessionId")?,
                email: text("email"),
                name: text("displayName"),
                active: s.get("isActive").and_then(Value::as_bool).unwrap_or(false),
                workspace,
            })
        })
        .collect()
}

/// Codex's server with the user's own home: account calls go to Codex's own sign-in store, which is
/// never read here.
fn account_server(paths: &Paths) -> Result<Server> {
    let program = program(paths).ok_or_else(|| anyhow!(say("Codex bulunamadı", "Codex was not found")))?;
    fsx::create_private_dir_all(&dir(paths))?;
    Server::start(&program, &paths.codex_home, &paths.home, &dir(paths).join("accounts.log"))
}

fn list_accounts(server: &mut Server) -> Result<Vec<CodexAccount>> {
    let answer = server.call("accountSession/list", json!({ "refreshWorkspaceMetadata": false }), Duration::from_secs(60))?;
    Ok(accounts_of(&answer))
}

/// The accounts signed in to Codex.
pub fn accounts(paths: &Paths) -> Result<Vec<CodexAccount>> {
    list_accounts(&mut account_server(paths)?)
}

/// Make another signed-in account Codex's active one, without signing out or in. Codex's app may
/// show it only once it is opened again.
pub fn switch(ctx: &Ctx, session: &str) -> Result<Vec<CodexAccount>> {
    let mut server = account_server(&ctx.paths)?;
    let signed_in = list_accounts(&mut server)?;
    let target = signed_in
        .iter()
        .find(|a| a.session_id == session)
        .ok_or_else(|| anyhow!(say("Bu hesap Codex'te giriş yapmış değil", "That account is not signed in to Codex")))?;
    if !target.active {
        let workspace = target.workspace.clone().ok_or_else(|| anyhow!("that account has no workspace"))?;
        server.call(
            "accountSession/switch",
            json!({ "sessionId": session, "accountId": workspace, "allowBrowserLogin": false }),
            Duration::from_secs(120),
        )?;
        ctx.log(format!("codex: switched to {}", target.email.as_deref().unwrap_or("another account")));
    }
    list_accounts(&mut server)
}

// ------------------------------------------------------------------------------------ one-way transfer

/// What `send` did with each Claude conversation.
#[derive(Clone, Debug, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Sent {
    /// Claude transcript id -> the Codex thread it became (or was added to).
    pub sent: BTreeMap<String, String>,
    /// Claude transcript id -> why it was not sent.
    pub failed: BTreeMap<String, String>,
}

/// The ids of the threads in Codex's list right now (archived ones left out), from a clone of its
/// state database.
fn live_threads(paths: &Paths) -> Option<HashSet<String>> {
    // `state_<version>.sqlite`, the newest by its number: as text, `state_9` would come after `state_10`.
    let (_, newest) = fs::read_dir(&paths.codex_home)
        .ok()?
        .flatten()
        .filter_map(|e| {
            let name = e.file_name().to_string_lossy().into_owned();
            let version: u64 = name.strip_prefix("state_")?.strip_suffix(".sqlite")?.parse().ok()?;
            Some((version, e.path()))
        })
        .max()?;
    let clone = open_clone(&newest).ok()?;
    let mut stmt = clone.db.prepare("SELECT id FROM threads WHERE archived = 0").ok()?;
    stmt.start(&[]).ok()?;
    let mut out = HashSet::new();
    while stmt.next().ok()? {
        if let Some(id) = stmt.text(0) {
            out.insert(id);
        }
    }
    Some(out)
}

/// Codex's record of what its importer took: path, thread, and when (seconds since 1970).
fn import_records(paths: &Paths) -> Vec<(String, String, i64)> {
    let path = paths.codex_home.join("external_agent_session_imports.json");
    let Ok(value) = fsx::read_json(&path, 256 << 20) else { return Vec::new() };
    value
        .get("records")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|r| {
            Some((
                r.get("source_path")?.as_str()?.to_string(),
                r.get("imported_thread_id")?.as_str()?.to_string(),
                r.get("imported_at").and_then(Value::as_i64).unwrap_or(0),
            ))
        })
        .collect()
}

/// A Claude conversation Codex has a thread of.
#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct InCodex {
    pub thread: String,
    /// When Codex took it, seconds since 1970.
    pub imported_at: i64,
    /// The conversation went on in Claude after Codex took it.
    pub behind: bool,
}

/// The Claude transcript a path Codex imported stands for: our clones keep its folder's name
/// (with `~N` after it for a later generation) and its file name.
fn original_of(paths: &Paths, source: &Path) -> Option<PathBuf> {
    let name = source.file_name()?;
    let folder = source.parent()?.file_name()?.to_string_lossy().into_owned();
    let folder = match folder.rsplit_once('~') {
        Some((base, n)) if !base.is_empty() && n.chars().all(|c| c.is_ascii_digit()) => base.to_string(),
        _ => folder,
    };
    paths.projects.iter().map(|root| root.join(&folder).join(name)).find(|p| p.is_file())
}

/// Which Claude transcripts Codex has a thread of, by transcript id: made by its importer, from
/// our clones or from Claude's own folder. A thread archived or deleted in Codex does not count.
/// Codex is not started.
pub fn sent(paths: &Paths) -> BTreeMap<String, InCodex> {
    let live = live_threads(paths);
    let mut out: BTreeMap<String, InCodex> = BTreeMap::new();
    for (source, thread, imported_at) in import_records(paths) {
        if live.as_ref().is_some_and(|threads| !threads.contains(&thread)) {
            continue;
        }
        let path = PathBuf::from(&source);
        if path.extension().and_then(|e| e.to_str()) != Some("jsonl") {
            continue;
        }
        let Some(id) = path.file_stem().map(|s| s.to_string_lossy().into_owned()) else { continue };
        if out.get(&id).is_some_and(|known| known.imported_at >= imported_at) {
            continue;
        }
        let original = original_of(paths, &path);
        let changed = original
            .as_ref()
            .and_then(|p| fs::metadata(p).ok())
            .and_then(|m| m.modified().ok())
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs() as i64);
        // A second of slack: Codex writes its time after it read the file. A new time alone does not
        // tell, as listing a transcript in an account gives it one: something has to be said after.
        let behind =
            changed.is_some_and(|at| at > imported_at + 1) && original.is_some_and(|p| said_after(&p, imported_at));
        out.insert(id, InCodex { thread, imported_at, behind });
    }
    // A transcript written from a Codex thread is in Codex already: that thread.
    let on_disk = transcripts_on_disk(paths);
    for (thread, record) in load_carried(paths).threads {
        if out.contains_key(&record.transcript) || live.as_ref().is_some_and(|threads| !threads.contains(&thread)) {
            continue;
        }
        let Some(path) = on_disk.get(&record.transcript) else { continue };
        let changed = fs::metadata(path)
            .ok()
            .and_then(|m| m.modified().ok())
            .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
            .map(|d| d.as_secs() as i64);
        let behind = changed.is_some_and(|at| at > record.carried_at + 1) && !ends_with_carried(path);
        out.insert(record.transcript.clone(), InCodex { thread, imported_at: record.carried_at, behind });
    }
    out
}

/// Give Codex these Claude conversations, through its own importer: one way, what is said in Codex
/// afterwards stays there. A conversation Codex already has gets what is new added; one that went
/// on in Codex, or was removed there, becomes a new thread.
pub fn send(ctx: &Ctx, ids: &[String]) -> Result<Sent> {
    let paths = &ctx.paths;
    let program = program(paths).ok_or_else(|| anyhow!(say("Codex bulunamadı", "Codex was not found")))?;
    let claude = ClaudeSide::read(ctx);
    let root = feeds(paths);
    let mut out = Sent::default();
    let mut todo: Vec<(String, Transcript, String, Option<String>)> = Vec::new();
    for id in ids {
        let current = if claude.now.contains_key(id) { Some(id.clone()) } else { claude.follow(id) };
        let Some(transcript) = current.and_then(|c| claude.now.get(&c)) else {
            out.failed.insert(id.clone(), say("Konuşma dökümü bulunamadı", "The transcript was not found").into());
            continue;
        };
        let Some(cwd) = cwd_of(&transcript.path) else {
            out.failed.insert(id.clone(), say("Konuşmanın klasörü bilinmiyor", "The conversation's folder is not known").into());
            continue;
        };
        // Codex's importer passes over a conversation whose folder is not on this Mac, without a word.
        if !Path::new(&cwd).is_dir() {
            out.failed.insert(
                id.clone(),
                say(
                    "Konuşmanın klasörü bu Mac'te yok; Codex klasörü olmayan konuşmayı almıyor",
                    "The conversation's folder is not on this Mac; Codex does not take a conversation without one",
                )
                .into(),
            );
            continue;
        }
        todo.push((id.clone(), transcript.clone(), cwd, claude.titles.get(&transcript.id).cloned()));
    }
    if todo.is_empty() {
        return Ok(out);
    }
    fsx::create_private_dir_all(&dir(paths))?;
    let _lock = Lock::acquire_at(&dir(paths).join("lock"), Duration::from_secs(10))?;
    let mut codex = AppServer::start(&program, paths)?;
    for generation in 0..6 {
        if todo.is_empty() {
            break;
        }
        let mut again = Vec::new();
        for chunk in todo.chunks(BATCH) {
            let mut batch = Vec::new();
            for (_, transcript, cwd, title) in chunk {
                let path = root.join(feed_name(&transcript.path, &transcript.id, generation));
                clone_into(&transcript.path, &path)?;
                batch.push(Feed { path, cwd: cwd.clone(), title: title.clone() });
            }
            let answers = codex.import(&batch)?;
            for ((item, feed), answer) in chunk.iter().zip(&batch).zip(answers) {
                // Codex keeps what it took; the clone is not needed after.
                let _ = fs::remove_file(&feed.path);
                match answer {
                    Imported::Thread(thread) => {
                        out.sent.insert(item.0.clone(), thread);
                    }
                    // The thread went on in Codex, or is gone: its importer takes the conversation only
                    // under a path of its own.
                    Imported::Declined => again.push(item.clone()),
                    Imported::Failed(why) => {
                        out.failed.insert(item.0.clone(), why);
                    }
                }
            }
        }
        todo = again;
    }
    for (id, ..) in todo {
        out.failed.insert(id, say("Codex konuşmayı almadı", "Codex did not take the conversation").into());
    }
    ctx.log(format!("codex: {} conversation(s) sent, {} not", out.sent.len(), out.failed.len()));
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Config, FakeDesktop, LogSink};
    use std::time::SystemTime;

    const ACCOUNTS: [&str; 2] = [
        "aaaaaaaa-0000-4000-8000-000000000001/0a0a0a0a-0000-4000-8000-000000000001",
        "bbbbbbbb-0000-4000-8000-000000000002/0b0b0b0b-0000-4000-8000-000000000002",
    ];
    const EMPTY: &str = "aaaaaaaa-0000-4000-8000-000000000001/0b0b0b0b-0000-4000-8000-000000000002";

    struct Env {
        _tmp: tempfile::TempDir,
        root: PathBuf,
        ctx: Ctx,
    }

    fn env() -> Env {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().to_path_buf();
        for (n, account) in ACCOUNTS.iter().enumerate() {
            // Her hesabın bir oturumu olur: boş klasör hesap sayılmaz.
            let folder = root.join("Claude/claude-code-sessions").join(account);
            fs::create_dir_all(&folder).unwrap();
            let seed = format!("5eed0000-0000-4000-8000-00000000000{n}");
            fs::write(folder.join(format!("local_{seed}.json")), json!({ "sessionId": format!("local_{seed}"), "cliSessionId": seed, "cwd": "/work" }).to_string()).unwrap();
        }
        // Desktop'ın hesap değiştirirken bıraktığı boş klasör.
        fs::create_dir_all(root.join("Claude/claude-code-sessions").join(EMPTY)).unwrap();
        let mut p = Paths::new(root.join("Claude"), root.join("state"));
        p.desktop_logs = root.join("logs");
        p.projects = vec![root.join("projects")];
        p.claude_settings = root.join("settings.json");
        p.claude_json = root.join("claude.json");
        p.codex_home = root.join("codex");
        let ctx = Ctx::new(p, Config::default(), FakeDesktop { running: Some(false), active: None }, LogSink::Silent);
        Env { _tmp: tmp, root, ctx }
    }

    #[test]
    fn a_transcript_desktop_moved_on_from_is_followed() {
        let e = env();
        let folder = e.root.join("projects/-work");
        fs::create_dir_all(&folder).unwrap();
        let (old, new) = ("cccc0000-0000-4000-8000-000000000001", "cccc0000-0000-4000-8000-000000000002");
        for id in [old, new] {
            fs::write(folder.join(format!("{id}.jsonl")), format!("{{\"cwd\":\"/work\",\"sessionId\":\"{id}\"}}\n")).unwrap();
        }
        let records = e.root.join("Claude/claude-code-sessions").join(ACCOUNTS[0]);
        fs::write(
            records.join("local_dddd0000-0000-4000-8000-000000000001.json"),
            json!({ "sessionId": "local_dddd0000-0000-4000-8000-000000000001", "cliSessionId": new,
                    "priorCliSessionIds": [old], "cwd": "/work", "title": "Bir konuşma" }).to_string(),
        )
        .unwrap();
        let claude = ClaudeSide::read(&e.ctx);
        assert!(!claude.now.contains_key(old), "eski döküm kullanımda sayılmaz");
        assert_eq!(claude.follow(old).as_deref(), Some(new));
        assert_eq!(claude.titles.get(new).map(String::as_str), Some("Bir konuşma"));
        assert_eq!(cwd_of(&claude.now[new].path).as_deref(), Some("/work"));
    }

    #[test]
    fn a_codex_thread_becomes_a_claude_transcript_and_only_new_turns_follow() {
        let e = env();
        let thread = Thread { id: "t-1".into(), cwd: "/work".into(), name: Some("Bir iş".into()), preview: None, updated_ms: 1_000 };
        let turn = |id: &str, prompt: &str, answer: &str| Turn {
            id: id.into(),
            finished: true,
            at_ms: Some(1_000),
            messages: vec![(Role::User, vec![Part::Text(prompt.into())]), (Role::Assistant, vec![Part::Text(answer.into())])],
        };
        let said = |path: &Path| {
            fs::read_to_string(path)
                .unwrap()
                .lines()
                .filter_map(|l| serde_json::from_str::<Value>(l).ok())
                .filter(|v| matches!(v["type"].as_str(), Some("user" | "assistant")))
                .count()
        };
        let mut carried = Carried::default();
        let id = carry(&e.ctx, &mut carried, &transcripts_on_disk(&e.ctx.paths), &thread, &[turn("a", "soru", "yanıt")]).unwrap();
        assert_eq!(id, carried_id("t-1"));
        assert_eq!(id, carried_id("t-1"), "the same id every time");
        let path = e.root.join("projects").join(project_folder("/work")).join(format!("{id}.jsonl"));
        let text = fs::read_to_string(&path).unwrap();
        assert!(text.contains("Codex'ten aktarıldı") && text.contains("yanıt") && text.contains("Bir iş"), "{text}");
        assert_eq!(said(&path), 2);
        assert_eq!(cwd_of(&path).as_deref(), Some("/work"));

        // Again with one turn more: only that one goes at the end, hanging from the last line.
        let later = Thread { updated_ms: 2_000, ..thread.clone() };
        let turns = [turn("a", "soru", "yanıt"), turn("b", "ikinci", "ikinci yanıt")];
        carry(&e.ctx, &mut carried, &transcripts_on_disk(&e.ctx.paths), &later, &turns).unwrap();
        assert_eq!(said(&path), 4);
        assert_eq!(last_link(&path).unwrap(), Some(carried_line_id(&id, "b:1")));
        assert_eq!(carried.threads["t-1"].turns, ["a", "b"]);
        assert_eq!(carried.threads["t-1"].updated_ms, 2_000);
        // Nothing new: nothing is written.
        carry(&e.ctx, &mut carried, &transcripts_on_disk(&e.ctx.paths), &later, &turns).unwrap();
        assert_eq!(said(&path), 4);

        // Listed in an account the way Claude adopts a terminal session; once only.
        let to = ACCOUNTS[1];
        let done = terminal::adopt(&e.ctx, to, &[id.clone(), "eeee0000-0000-4000-8000-000000000009".into()]).unwrap();
        assert_eq!(done.added, [id.clone()]);
        assert_eq!(done.not_added["eeee0000-0000-4000-8000-000000000009"], terminal::NotAdded::NotFound);
        let record: Value = serde_json::from_slice(
            &fs::read(e.root.join("Claude/claude-code-sessions").join(to).join(format!("local_{id}.json"))).unwrap(),
        )
        .unwrap();
        assert_eq!((record["cliSessionId"].as_str(), record["cwd"].as_str()), (Some(id.as_str()), Some("/work")));
        let again = terminal::adopt(&e.ctx, to, &[id.clone()]).unwrap();
        assert_eq!(again.not_added[&id], terminal::NotAdded::AlreadyThere);
    }

    #[test]
    fn a_codex_turn_reads_as_messages() {
        let turn = turn_of(&json!({ "id": "t1", "status": "completed", "startedAt": 2, "items": [
            { "type": "userMessage", "content": [{ "type": "text", "text": "dosyaları listele" }] },
            { "type": "reasoning" },
            { "type": "commandExecution", "command": "ls", "aggregatedOutput": "a.txt", "exitCode": 0 },
            { "type": "agentMessage", "text": "bir dosya var" },
        ] }));
        assert!(turn.finished && turn.at_ms == Some(2000));
        let rows = rows_of(&[turn]);
        assert_eq!(rows.len(), 2);
        assert_eq!((rows[0].1, rows[0].3.as_str()), (Role::User, "dosyaları listele"));
        assert!(rows[1].3.contains("ls") && rows[1].3.contains("a.txt") && rows[1].3.ends_with("bir dosya var"), "{}", rows[1].3);
        assert!(!turn_of(&json!({ "id": "t2", "status": "inProgress", "items": [] })).finished);
        assert!(thread_of(&json!({ "id": "s", "cwd": "/w", "updatedAt": 1, "source": { "subAgent": {} } })).is_none());
    }

    #[test]
    fn a_preview_loses_the_blocks_put_before_the_prompt() {
        assert_eq!(clean_title("<system-reminder>\nbir not\n</system-reminder>\n  Asıl   soru\nikinci satır").as_deref(), Some("Asıl soru ikinci satır"));
        assert_eq!(clean_title("<a>x</a><b>y</b>soru").as_deref(), Some("x y soru"));
        assert_eq!(clean_title("<pasted_content id=\"7d04\"> Bu MacBook </pasted_content> nedir").as_deref(), Some("Bu MacBook nedir"));
        assert_eq!(clean_title("<system-reminder>yalnız bu</system-reminder>"), None);
        assert_eq!(clean_title("a < b ve c > d").as_deref(), Some("a < b ve c > d"));
        assert_eq!(clean_title("<kapanmamış> soru").as_deref(), Some("<kapanmamış> soru"));
    }

    #[test]
    fn adopting_clears_the_deletion_mark_the_account_keeps() {
        let e = env();
        let folder = e.root.join("projects/-work");
        fs::create_dir_all(&folder).unwrap();
        let id = "ffff0000-0000-4000-8000-000000000001";
        fs::write(folder.join(format!("{id}.jsonl")), format!("{{\"cwd\":\"/work\",\"sessionId\":\"{id}\",\"type\":\"user\",\"message\":{{\"role\":\"user\",\"content\":\"soru\"}}}}\n")).unwrap();
        let account = e.root.join("Claude/claude-code-sessions").join(ACCOUNTS[1]);
        fs::write(account.join(format!("deleted_{id}")), "1000").unwrap();
        let done = terminal::adopt(&e.ctx, ACCOUNTS[1], &[id.to_string()]).unwrap();
        assert_eq!(done.added, [id.to_string()]);
        assert!(account.join(format!("local_{id}.json")).is_file());
        assert!(!account.join(format!("deleted_{id}")).exists(), "the mark that would make it go again went to the trash");
    }

    #[test]
    fn new_turns_wait_while_claude_code_has_the_conversation_open() {
        let e = env();
        let thread = Thread { id: "t-open".into(), cwd: "/work".into(), name: None, preview: Some("soru".into()), updated_ms: 1_000 };
        let turn = |id: &str| Turn {
            id: id.into(),
            finished: true,
            at_ms: Some(1_000),
            messages: vec![(Role::User, vec![Part::Text(format!("soru {id}"))]), (Role::Assistant, vec![Part::Text(format!("yanıt {id}"))])],
        };
        let mut carried = Carried::default();
        let id = carry(&e.ctx, &mut carried, &transcripts_on_disk(&e.ctx.paths), &thread, &[turn("a")]).unwrap();
        let path = e.root.join("projects").join(project_folder("/work")).join(format!("{id}.jsonl"));
        let before = fs::read(&path).unwrap();
        let sessions = e.root.join("sessions");
        fs::create_dir_all(&sessions).unwrap();
        let me = std::process::id();
        fs::write(sessions.join(format!("{me}.json")), json!({ "pid": me, "sessionId": id }).to_string()).unwrap();
        let later = Thread { updated_ms: 2_000, ..thread.clone() };
        let refused = carry(&e.ctx, &mut carried, &transcripts_on_disk(&e.ctx.paths), &later, &[turn("a"), turn("b")]);
        assert!(refused.is_err(), "nothing goes at the end of a conversation Claude Code has open");
        assert_eq!(fs::read(&path).unwrap(), before);
        assert_eq!(carried.threads["t-open"].turns, ["a"], "the turn waits for the next time");
    }

    #[test]
    fn an_unreadable_record_of_what_was_carried_is_set_aside() {
        let e = env();
        let paths = &e.ctx.paths;
        fs::create_dir_all(dir(paths)).unwrap();
        fs::write(carried_file(paths), "{ bozuk").unwrap();
        assert!(load_carried(paths).threads.is_empty());
        assert!(!carried_file(paths).exists());
        let aside: Vec<_> = fs::read_dir(dir(paths)).unwrap().flatten()
            .filter(|e| e.file_name().to_string_lossy().starts_with("carried.json.unreadable-")).collect();
        assert_eq!(aside.len(), 1);
    }

    #[test]
    fn a_later_generation_goes_under_a_folder_of_its_own() {
        let path = Path::new("/p/-work/abc.jsonl");
        assert_eq!(feed_name(path, "abc", 0), "-work/abc.jsonl");
        assert_eq!(feed_name(path, "abc", 2), "-work~2/abc.jsonl");
    }

    #[test]
    fn codex_accounts_read_with_their_workspace() {
        let accounts = accounts_of(&json!({ "activeSessionId": "s1", "sessions": [
            { "sessionId": "s1", "email": "a@x.com", "isActive": true, "lastUsedAt": 1, "workspaces": [{ "accountId": "w1", "kind": "personal" }] },
            { "sessionId": "s2", "email": "b@x.com", "displayName": "B", "isActive": false, "lastUsedAt": 2,
              "selectedWorkspaceAccountId": "w3", "workspaces": [{ "accountId": "w2" }, { "accountId": "w3" }] },
            { "email": "no-session@x.com" },
        ] }));
        assert_eq!(accounts.len(), 2);
        assert!(accounts[0].active && accounts[0].workspace.as_deref() == Some("w1"));
        assert_eq!((accounts[1].name.as_deref(), accounts[1].workspace.as_deref()), (Some("B"), Some("w3")));
    }

    #[test]
    fn what_codex_took_is_read_with_whether_claude_went_on() {
        let e = env();
        let paths = &e.ctx.paths;
        let folder = e.root.join("projects/-work");
        fs::create_dir_all(&folder).unwrap();
        let now = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).unwrap().as_secs() as i64;
        let fresh = "aaaa0000-0000-4000-8000-000000000001";
        let went_on = "aaaa0000-0000-4000-8000-000000000002";
        let elsewhere = "aaaa0000-0000-4000-8000-000000000003";
        for id in [fresh, went_on] {
            fs::write(folder.join(format!("{id}.jsonl")), "{}\n").unwrap();
        }
        let old = SystemTime::UNIX_EPOCH + Duration::from_secs((now - 600) as u64);
        File::options().write(true).open(folder.join(format!("{fresh}.jsonl"))).unwrap().set_modified(old).unwrap();
        fs::create_dir_all(&paths.codex_home).unwrap();
        let feed = feeds(paths);
        let records = json!({ "records": [
            { "source_path": feed.join(format!("-work/{fresh}.jsonl")), "imported_thread_id": "t1", "imported_at": now - 300 },
            { "source_path": feed.join(format!("-work~2/{went_on}.jsonl")), "imported_thread_id": "t2", "imported_at": now - 300 },
            { "source_path": feed.join(format!("-elsewhere/{elsewhere}.jsonl")), "imported_thread_id": "t3", "imported_at": now - 300 },
            { "source_path": "/somewhere/notes.md", "imported_thread_id": "t4", "imported_at": now },
        ]});
        fs::write(paths.codex_home.join("external_agent_session_imports.json"), records.to_string()).unwrap();
        let found = sent(paths);
        assert_eq!(found.len(), 3, "{found:?}");
        assert_eq!(found[fresh].thread, "t1");
        assert!(!found[fresh].behind, "Codex aldıktan sonra değişmedi");
        assert!(found[went_on].behind, "Codex aldıktan sonra Claude'da sürdü");
        assert!(!found[elsewhere].behind, "dökümü bulunamayan geride sayılmaz");
    }

    fn a_turn(id: &str) -> Turn {
        Turn {
            id: id.into(),
            finished: true,
            at_ms: Some(1_000),
            messages: vec![(Role::User, vec![Part::Text("soru".into())]), (Role::Assistant, vec![Part::Text("yanıt".into())])],
        }
    }

    #[test]
    fn a_carried_conversation_listed_in_an_account_is_not_behind_in_codex() {
        let e = env();
        let thread = Thread { id: "t-1".into(), cwd: "/work".into(), name: Some("Bir iş".into()), preview: None, updated_ms: 1_000 };
        let mut carried = Carried::default();
        let id = carry(&e.ctx, &mut carried, &transcripts_on_disk(&e.ctx.paths), &thread, &[a_turn("a")]).unwrap();
        // Carried a while ago, then listed in an account: adopting it gives the transcript a new time.
        carried.threads.get_mut("t-1").unwrap().carried_at -= 600;
        save_carried(&e.ctx.paths, &carried).unwrap();
        assert_eq!(terminal::adopt(&e.ctx, ACCOUNTS[1], &[id.clone()]).unwrap().added, [id.clone()]);
        let found = sent(&e.ctx.paths);
        assert_eq!(found[&id].thread, "t-1");
        assert!(!found[&id].behind, "nothing was said in Claude after it was carried");
        // What is said in Claude afterwards counts.
        let path = transcripts_on_disk(&e.ctx.paths)[&id].clone();
        let line = json!({ "type": "user", "uuid": "c-1", "parentUuid": last_link(&path).unwrap(), "sessionId": id,
                           "cwd": "/work", "message": { "role": "user", "content": "devam" } });
        writeln!(OpenOptions::new().append(true).open(&path).unwrap(), "{line}").unwrap();
        assert!(sent(&e.ctx.paths)[&id].behind);
    }

    #[test]
    fn a_transcript_codex_took_is_not_behind_for_a_new_time_alone() {
        let e = env();
        let paths = &e.ctx.paths;
        let id = "aaaa0000-0000-4000-8000-000000000004";
        let folder = e.root.join("projects/-work");
        fs::create_dir_all(&folder).unwrap();
        let now = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).unwrap().as_secs() as i64;
        let said = |at: i64, uuid: &str| {
            json!({ "type": "user", "uuid": uuid, "sessionId": id, "cwd": "/work", "timestamp": iso(Some(at * 1000)),
                    "message": { "role": "user", "content": "soru" } })
        };
        let path = folder.join(format!("{id}.jsonl"));
        fs::write(&path, format!("{}\n", said(now - 900, "u-1"))).unwrap();
        fs::create_dir_all(&paths.codex_home).unwrap();
        let records = json!({ "records": [
            { "source_path": feeds(paths).join(format!("-work/{id}.jsonl")), "imported_thread_id": "t1", "imported_at": now - 300 },
        ]});
        fs::write(paths.codex_home.join("external_agent_session_imports.json"), records.to_string()).unwrap();
        // Listed in an account since, which gives it a new time; nothing was said.
        File::options().write(true).open(&path).unwrap().set_modified(SystemTime::now()).unwrap();
        assert!(!sent(paths)[id].behind);
        // Said in Claude after Codex took it.
        writeln!(OpenOptions::new().append(true).open(&path).unwrap(), "{}", said(now, "u-2")).unwrap();
        assert!(sent(paths)[id].behind);
    }

    #[test]
    fn a_carried_conversation_is_titled_as_the_list_shows_it() {
        let e = env();
        let preview = "<system-reminder>\nbir not\n</system-reminder>\n  Asıl   soru\nikinci satır";
        let thread = Thread { id: "t-2".into(), cwd: "/work".into(), name: None, preview: Some(preview.into()), updated_ms: 1_000 };
        let id = carry(&e.ctx, &mut Carried::default(), &transcripts_on_disk(&e.ctx.paths), &thread, &[a_turn("a")]).unwrap();
        let path = transcripts_on_disk(&e.ctx.paths)[&id].clone();
        assert_eq!(crate::transcript::summarize(&path).unwrap().title.as_deref(), Some("Asıl soru ikinci satır"));
    }

    #[test]
    fn a_copy_into_the_account_that_does_not_happen_is_told() {
        let e = env();
        // Account 0 lists the conversation; account 1 has it marked as deleted and is open in Claude.
        let (session, transcript) = ("dddd0000-0000-4000-8000-000000000002", "cccc0000-0000-4000-8000-000000000003");
        let folder = |n: usize| e.root.join("Claude/claude-code-sessions").join(ACCOUNTS[n]);
        let record = json!({ "sessionId": format!("local_{session}"), "cliSessionId": transcript, "cwd": "/work" });
        fs::write(folder(0).join(format!("local_{session}.json")), record.to_string()).unwrap();
        fs::write(folder(1).join(format!("deleted_{session}")), "1000").unwrap();
        let open = FakeDesktop { running: Some(true), active: Some(vec![ACCOUNTS[1].to_string()]) };
        let ctx = Ctx::new(e.ctx.paths.clone(), Config::default(), open, LogSink::Silent);
        let done = list_in(&ctx, ACCOUNTS[1], &[transcript.to_string()]).unwrap();
        assert!(done.added.is_empty());
        assert_eq!(done.errors.len(), 1, "{done:?}");
        assert!(!folder(1).join(format!("local_{session}.json")).exists());
    }

    #[test]
    fn the_newest_state_database_goes_by_its_number() {
        let sqlite = Path::new("/usr/bin/sqlite3");
        if !sqlite.is_file() {
            return;
        }
        let e = env();
        let home = &e.ctx.paths.codex_home;
        fs::create_dir_all(home).unwrap();
        for (version, thread) in [(9, "old"), (10, "new")] {
            let sql = format!("CREATE TABLE threads (id TEXT, archived INTEGER); INSERT INTO threads VALUES ('{thread}', 0);");
            let made = Command::new(sqlite).arg(home.join(format!("state_{version}.sqlite"))).arg(sql).status().unwrap();
            assert!(made.success());
        }
        assert_eq!(live_threads(&e.ctx.paths), Some(HashSet::from(["new".to_string()])));
    }
}
