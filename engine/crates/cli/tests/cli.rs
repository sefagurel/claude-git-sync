//! What the desktop app relies on: the tool's `--json` output and options. Every test builds its
//! own temporary tree; nothing touches real data.

use serde_json::{json, Value};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};
use std::time::{Duration, UNIX_EPOCH};

const A: &str = "aaaaaaaa-0000-4000-8000-000000000001/0a0a0a0a-0000-4000-8000-000000000001";
const B: &str = "bbbbbbbb-0000-4000-8000-000000000002/0b0b0b0b-0000-4000-8000-000000000002";
const C: &str = "cccccccc-0000-4000-8000-000000000003/0c0c0c0c-0000-4000-8000-000000000003";
const S1: &str = "11111111-0000-4000-8000-000000000001";
const S2: &str = "22222222-0000-4000-8000-000000000002";

struct Env {
    _tmp: tempfile::TempDir,
    root: PathBuf,
}

impl Env {
    fn new() -> Env {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().to_path_buf();
        for key in [A, B, C] {
            fs::create_dir_all(root.join("Claude/claude-code-sessions").join(key)).unwrap();
        }
        for dir in ["projects", "logs", "state", "codex"] {
            fs::create_dir_all(root.join(dir)).unwrap();
        }
        Env { _tmp: tmp, root }
    }

    fn command(&self, args: &[&str]) -> Command {
        let mut command = Command::new(env!("CARGO_BIN_EXE_cc-same"));
        command
            .arg("--user-data")
            .arg(self.root.join("Claude"))
            .arg("--state-dir")
            .arg(self.root.join("state"))
            .args(args)
            .env("CC_SAME_FAKE_RUNNING", "0")
            .env("CC_SAME_PROJECTS", self.root.join("projects"))
            .env("CC_SAME_CLAUDE_JSON", self.root.join("claude.json"))
            .env("CC_SAME_DESKTOP_LOG_DIR", self.root.join("logs"))
            .env("CC_SAME_CODEX_HOME", self.root.join("codex"))
            .env("CC_SAME_CODEX_BIN", self.root.join("no-codex"))
            .env("HOME", self.root.join("home"));
        command
    }

    fn run(&self, args: &[&str]) -> Output {
        self.command(args).output().unwrap()
    }

    fn json(&self, args: &[&str]) -> Value {
        let out = self.run(&[args, &["--json"]].concat());
        assert!(out.status.success(), "{args:?}: {}", String::from_utf8_lossy(&out.stderr));
        serde_json::from_slice(&out.stdout).unwrap()
    }

    fn folder(&self, key: &str) -> PathBuf {
        self.root.join("Claude/claude-code-sessions").join(key)
    }

    fn record(&self, key: &str, id: &str, mtime_ms: u64, fields: Value) {
        let path = self.folder(key).join(format!("local_{id}.json"));
        let mut d = json!({ "sessionId": format!("local_{id}"), "cliSessionId": id, "cwd": "/w" });
        for (k, v) in fields.as_object().unwrap() {
            d[k] = v.clone();
        }
        fs::write(&path, d.to_string()).unwrap();
        let f = fs::OpenOptions::new().write(true).open(&path).unwrap();
        f.set_modified(UNIX_EPOCH + Duration::from_millis(mtime_ms)).unwrap();
    }

    fn transcript(&self, id: &str, lines: &[Value]) -> PathBuf {
        let dir = self.root.join("projects/-w");
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join(format!("{id}.jsonl"));
        let body: Vec<String> = lines.iter().map(Value::to_string).collect();
        fs::write(&path, body.join("\n") + "\n").unwrap();
        path
    }
}

fn exists(path: &Path) -> bool {
    fs::symlink_metadata(path).is_ok()
}

#[test]
fn switching_accounts_speaks_json_and_says_why_not() {
    let e = Env::new();
    let ada = A.split('/').next().unwrap();
    let data = e.root.join("Claude");
    let config = json!({ "lastKnownAccountUuid": ada, "oauth:tokenCacheV2": "tokens of ada", "locale": "tr" });
    fs::write(data.join("config.json"), config.to_string()).unwrap();
    fs::write(data.join("Cookies"), "cookies of ada").unwrap();
    let why_not = |out: Output| {
        assert_eq!(out.status.code(), Some(2));
        String::from_utf8_lossy(&out.stderr).lines().last().unwrap_or_default().to_string()
    };

    let found = e.json(&["logins"]);
    assert_eq!((&found["signedIn"], &found["saved"]), (&json!(ada), &json!([])));

    // Nothing moves while Claude is open, and the app is told so.
    let out = e.command(&["add", "--json"]).env("CC_SAME_FAKE_RUNNING", "1").output().unwrap();
    assert_eq!(why_not(out), "code: claudeOpen");
    assert!(exists(&data.join("Cookies")));

    let done = e.json(&["add"]);
    assert_eq!((&done["from"], &done["to"]), (&json!(ada), &Value::Null));
    assert!(!exists(&data.join("Cookies")));
    let found = e.json(&["logins"]);
    assert_eq!(found["signedIn"], Value::Null);
    assert_eq!(found["saved"][0]["account"], ada);
    assert_eq!(found["saved"][0]["stale"], false);
    assert_eq!(found["interrupted"], false);
    assert!(!found.to_string().contains("tokens of ada"), "what is kept never shows");

    let done = e.json(&["switch", ada]);
    assert_eq!((&done["from"], &done["to"]), (&Value::Null, &json!(ada)));
    assert_eq!(fs::read_to_string(data.join("Cookies")).unwrap(), "cookies of ada");
    let config: Value = serde_json::from_slice(&fs::read(data.join("config.json")).unwrap()).unwrap();
    assert_eq!((&config["oauth:tokenCacheV2"], &config["locale"]), (&json!("tokens of ada"), &json!("tr")));

    let nobody = B.split('/').next().unwrap();
    assert_eq!(why_not(e.run(&["switch", nobody, "--json"])), "code: nothingSaved");
    assert_eq!(why_not(e.run(&["forget", "../../home", "--json"])), "code: nothingSaved");
    assert_eq!(why_not(e.run(&["forget", ada, "--json"])), "code: signedIn");
}

#[test]
fn copying_reports_what_happened() {
    let e = Env::new();
    e.record(A, S1, 100_000, json!({ "title": "one" }));
    let status = e.json(&["compare", "--from", A, "--to", B]);
    assert_eq!(status["sessions"][S1], "missing");
    let dry = e.json(&["copy", "--dry-run", "--from", A, "--to", B, S1]);
    assert_eq!((&dry["dryRun"], &dry["copied"]), (&json!(true), &json!([S1])));
    assert!(!exists(&e.folder(B).join(format!("local_{S1}.json"))));
    let done = e.json(&["copy", "--from", A, "--to", B, S1, "not-there"]);
    assert_eq!(done["copied"], json!([S1]));
    assert_eq!((&done["skipped"][0]["session"], &done["skipped"][0]["why"]), (&json!("not-there"), &json!("notFound")));
    assert_eq!(e.json(&["compare", "--from", A, "--to", B])["sessions"][S1], "same");
    assert!(!e.run(&["copy", "--from", A, "--to", A, S1]).status.success());
}

fn prompt(uuid: &str, parent: Option<&str>, text: &str) -> Value {
    json!({ "type": "user", "uuid": uuid, "parentUuid": parent, "cwd": "/w", "entrypoint": "cli",
            "timestamp": "2026-10-01T10:00:00Z", "message": { "role": "user", "content": text } })
}

#[test]
fn terminal_sessions_are_listed() {
    let e = Env::new();
    fs::write(
        e.root.join("claude.json"),
        json!({ "oauthAccount": { "accountUuid": "a", "emailAddress": "a@b.c" } }).to_string(),
    )
    .unwrap();
    e.transcript(S2, &[prompt("u", None, "merhaba")]);
    let list = e.json(&["terminal"]);
    assert_eq!(list["login"]["email"], "a@b.c");
    let found = &list["sessions"][0];
    assert_eq!((&found["id"], &found["title"], &found["source"]), (&json!(S2), &json!("merhaba"), &json!("terminal")));
    assert_eq!(
        (&found["cwd"], &found["hasConversation"], &found["deletedSomewhere"]),
        (&json!("/w"), &json!(true), &json!(false))
    );
}

#[test]
fn the_state_of_things_reads_as_json() {
    let e = Env::new();
    let updating = e.json(&["updating"]);
    assert!(updating["updating"].is_boolean());
    assert_eq!(e.json(&["live"])["sessions"], json!([]));
    assert_eq!(e.json(&["codex", "status"])["status"]["program"], Value::Null, "no Codex in the test");
    assert_eq!(e.json(&["codex", "sent"])["sent"], json!({}));
}

#[test]
fn what_codex_took_is_told_by_transcript() {
    let e = Env::new();
    let path = e.transcript(S1, &[prompt("u", None, "merhaba")]);
    let feed = e.root.join("state/codex/home/.claude/projects/-w").join(format!("{S1}.jsonl"));
    let records = json!({ "records": [
        { "source_path": feed, "imported_thread_id": "thread-1", "imported_at": 4_000_000_000_i64 },
        { "source_path": path, "imported_thread_id": "thread-0", "imported_at": 1 },
    ] });
    fs::write(e.root.join("codex/external_agent_session_imports.json"), records.to_string()).unwrap();
    let sent = e.json(&["codex", "sent"])["sent"].clone();
    assert_eq!(sent[S1]["thread"], "thread-1", "the newest import counts");
    assert_eq!(sent[S1]["behind"], false);
    let out = e.run(&["codex", "send", S1, "--json"]);
    assert!(!out.status.success(), "no Codex program, nothing sent");
}

/// A backup as the app's zip holds it once unpacked.
fn a_backup(e: &Env, id: &str, session: &str, transcript: &[Value]) -> PathBuf {
    let root = e.root.join("backups");
    let records = root.join(id).join("app-support/claude-code-sessions").join(A);
    let projects = root.join(id).join("dot-claude/projects/-w");
    fs::create_dir_all(&records).unwrap();
    fs::create_dir_all(&projects).unwrap();
    let record = json!({ "sessionId": format!("local_{session}"), "cliSessionId": session, "cwd": "/w", "title": "yedekteki" });
    fs::write(records.join(format!("local_{session}.json")), record.to_string()).unwrap();
    let body: Vec<String> = transcript.iter().map(Value::to_string).collect();
    fs::write(projects.join(format!("{session}.jsonl")), body.join("\n") + "\n").unwrap();
    root
}

#[test]
fn a_session_comes_back_from_a_backup() {
    let e = Env::new();
    let root = a_backup(&e, "claude-session-backup", S1, &[prompt("u", None, "yedekten")]);
    let root = root.to_str().unwrap();
    let listed = e.json(&["recover", "backup-sessions", "--backup", "claude-session-backup", "--backups", root]);
    assert_eq!((&listed["sessions"][0]["id"], &listed["sessions"][0]["here"]), (&json!(S1), &json!("missing")));
    assert_eq!(listed["sessions"][0]["inBackup"], true);
    let args = ["recover", "backup-restore", "--backup", "claude-session-backup", "--session", S1, "--to", B, "--backups", root];
    let plan = e.json(&[&args[..], &["--dry-run"]].concat());
    assert_eq!((&plan["plan"]["blocked"], &plan["plan"]["writesRecord"], &plan["plan"]["copies"]), (&Value::Null, &json!(true), &json!(1)));
    let out = e.command(&[&args[..], &["--json"]].concat()).env("CC_SAME_FAKE_RUNNING", "1").output().unwrap();
    assert_eq!(String::from_utf8_lossy(&out.stderr).lines().last(), Some("code: claudeOpen"));
    let done = e.json(&args);
    assert_eq!((&done["done"]["wroteRecord"], &done["done"]["transcripts"]), (&json!(true), &json!(1)));
    assert!(exists(&e.folder(B).join(format!("local_{S1}.json"))));
    assert!(exists(&e.root.join("projects/-w").join(format!("{S1}.jsonl"))));
    // Once it is here, nothing is written over.
    let again = e.json(&[&args[..], &["--dry-run"]].concat());
    assert_eq!(again["plan"]["blocked"], "nothing");
    assert!(!e.run(&args).status.success());
}

#[test]
fn the_real_folder_cannot_be_lied_about() {
    // Pretending Claude is closed needs another folder than the real one.
    let source = include_str!("../src/main.rs");
    assert!(source.contains("if user_data == paths::default_user_data() { FakeDesktop::default() }"));
}
