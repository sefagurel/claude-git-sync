//! Copying chosen sessions and listing terminal sessions, against fake Claude Desktop data folders.
//! Every test builds its own temporary tree; nothing touches real data.

use cc_same_core::project_group::{self, Group, Message};
use cc_same_core::sessions::{compare, copy, plan_copy, CopyStatus, Skip};
use cc_same_core::{snapshot, terminal, Config, Ctx, FakeDesktop, LogSink, Paths};
use serde_json::{json, Value};
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{Duration, UNIX_EPOCH};

const A: &str = "aaaaaaaa-0000-4000-8000-000000000001/0a0a0a0a-0000-4000-8000-000000000001";
const B: &str = "bbbbbbbb-0000-4000-8000-000000000002/0b0b0b0b-0000-4000-8000-000000000002";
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
        for key in [A, B] {
            fs::create_dir_all(root.join("Claude/claude-code-sessions").join(key)).unwrap();
        }
        fs::create_dir_all(root.join("projects")).unwrap();
        fs::create_dir_all(root.join("logs")).unwrap();
        Env { _tmp: tmp, root }
    }

    fn ctx_with(&self, fake: FakeDesktop) -> Ctx {
        let mut p = Paths::new(self.root.join("Claude"), self.root.join("state"));
        p.desktop_logs = self.root.join("logs");
        p.projects = vec![self.root.join("projects")];
        p.claude_settings = self.root.join("claude-settings.json");
        p.claude_json = self.root.join("claude.json");
        Ctx::new(p, Config::default(), fake, LogSink::Silent)
    }

    fn ctx(&self) -> Ctx {
        self.ctx_with(FakeDesktop { running: Some(false), active: None })
    }

    /// Claude runs with the account of `key` open.
    fn ctx_open(&self, key: &str) -> Ctx {
        self.ctx_with(FakeDesktop { running: Some(true), active: Some(vec![key.to_string()]) })
    }

    fn folder(&self, key: &str) -> PathBuf {
        self.root.join("Claude/claude-code-sessions").join(key)
    }

    fn record(&self, key: &str, id: &str, mtime_ms: u64, fields: Value) -> PathBuf {
        let path = self.folder(key).join(format!("local_{id}.json"));
        let mut d = json!({ "sessionId": format!("local_{id}"), "cliSessionId": id, "cwd": "/w" });
        for (k, v) in fields.as_object().unwrap() {
            d[k] = v.clone();
        }
        fs::write(&path, d.to_string()).unwrap();
        set_mtime(&path, mtime_ms);
        path
    }

    fn read(&self, key: &str, id: &str) -> Value {
        serde_json::from_slice(&fs::read(self.folder(key).join(format!("local_{id}.json"))).unwrap()).unwrap()
    }

    fn transcript(&self, id: &str, cwd: Option<&str>, prompt: &str) -> PathBuf {
        let dir = self.root.join("projects/-w");
        fs::create_dir_all(&dir).unwrap();
        let path = dir.join(format!("{id}.jsonl"));
        let mut line = json!({ "type": "user", "entrypoint": "cli", "timestamp": "2026-10-01T10:00:00Z",
                               "message": { "role": "user", "content": prompt } });
        if let Some(cwd) = cwd {
            line["cwd"] = json!(cwd);
        }
        fs::write(&path, format!("{line}\n")).unwrap();
        set_mtime(&path, 1_000_000);
        path
    }
}

fn set_mtime(path: &Path, ms: u64) {
    let f = fs::OpenOptions::new().write(true).open(path).unwrap();
    f.set_modified(UNIX_EPOCH + Duration::from_millis(ms)).unwrap();
}

fn ids(list: &[&str]) -> Vec<String> {
    list.iter().map(|s| s.to_string()).collect()
}

#[test]
fn only_the_chosen_session_is_copied_and_it_keeps_its_time() {
    let e = Env::new();
    e.record(A, S1, 100_000, json!({ "title": "one" }));
    e.record(A, S2, 200_000, json!({ "title": "two" }));
    let (plan, out) = copy(&e.ctx(), A, B, &ids(&[S1]), &[]).unwrap();
    assert_eq!((plan.sessions, out.errors.len()), (ids(&[S1]), 0));
    assert_eq!(e.read(B, S1)["title"], "one");
    assert!(!e.folder(B).join(format!("local_{S2}.json")).exists());
    let md = fs::metadata(e.folder(B).join(format!("local_{S1}.json"))).unwrap();
    assert_eq!(md.modified().unwrap(), UNIX_EPOCH + Duration::from_millis(100_000));
    assert!(out.snapshot.is_some_and(|id| !snapshot::list(&e.ctx()).is_empty() && id.ends_with("copy")));
}

#[test]
fn account_bound_fields_do_not_travel_and_the_targets_own_stay() {
    let e = Env::new();
    e.record(
        A,
        S1,
        200_000,
        json!({ "title": "new", "bridgeSessionIds": ["a"], "enabledMcpTools": { "a": true },
                                     "promptAppendSnapshot": "from a", "toolSurfaceSnapshot": { "x": 1 } }),
    );
    e.record(A, S2, 200_000, json!({ "title": "fresh", "bridgeSessionIds": ["a"], "promptAppendSnapshot": "from a" }));
    e.record(B, S1, 100_000, json!({ "title": "old", "bridgeSessionIds": ["b"], "promptAppendSnapshot": "from b" }));
    copy(&e.ctx(), A, B, &ids(&[S1, S2]), &[]).unwrap();
    let updated = e.read(B, S1);
    assert_eq!(updated["title"], "new");
    assert_eq!((&updated["bridgeSessionIds"], &updated["promptAppendSnapshot"]), (&json!(["b"]), &json!("from b")));
    assert!(updated.get("enabledMcpTools").is_none() && updated.get("toolSurfaceSnapshot").is_none());
    let fresh = e.read(B, S2);
    assert!(fresh.get("bridgeSessionIds").is_none() && fresh.get("promptAppendSnapshot").is_none());
}

#[test]
fn the_conversation_further_on_is_the_newer_one_whatever_the_file_times() {
    let e = Env::new();
    let (before, now) = ("aaaa1111-0000-4000-8000-000000000001", "aaaa1111-0000-4000-8000-000000000002");
    // A went on into a new transcript; B was only opened later, so its file is newer.
    e.record(A, S1, 100_000, json!({ "cliSessionId": now, "priorCliSessionIds": [before], "lastActivityAt": 5_000, "completedTurns": 20, "lastFocusedAt": 4_000 }));
    e.record(B, S1, 900_000, json!({ "cliSessionId": before, "lastActivityAt": 1_000, "completedTurns": 10, "lastFocusedAt": 9_000 }));
    assert_eq!(compare(&e.ctx(), A, B).unwrap()[S1], CopyStatus::OlderInTarget);
    assert_eq!(compare(&e.ctx(), B, A).unwrap()[S1], CopyStatus::NewerInTarget);
    // With no transcript between them, the later activity, then the turns, tell.
    let (x, y) = ("aaaa1111-0000-4000-8000-000000000003", "aaaa1111-0000-4000-8000-000000000004");
    e.record(A, S2, 900_000, json!({ "cliSessionId": x, "lastActivityAt": 1_000 }));
    e.record(B, S2, 100_000, json!({ "cliSessionId": y, "lastActivityAt": 2_000 }));
    assert_eq!(compare(&e.ctx(), A, B).unwrap()[S2], CopyStatus::NewerInTarget);
}

#[test]
fn a_conversation_that_went_on_both_ways_is_not_picked_either_way() {
    let e = Env::new();
    let (shared, new) = ("bbbb2222-0000-4000-8000-000000000001", "bbbb2222-0000-4000-8000-000000000002");
    // A left the shared transcript at 3 000 and went on in a new one; B kept going in it until 8 000.
    e.record(A, S1, 900_000, json!({ "cliSessionId": new, "priorCliSessionIds": [shared], "priorCliSessionLeftAt": { shared: 3_000 }, "lastActivityAt": 5_000 }));
    e.record(B, S1, 100_000, json!({ "cliSessionId": shared, "lastActivityAt": 8_000 }));
    assert_eq!(compare(&e.ctx(), A, B).unwrap()[S1], CopyStatus::NewerInTarget);
    assert_eq!(compare(&e.ctx(), B, A).unwrap()[S1], CopyStatus::NewerInTarget);
    // B stopped before A left: A is simply further on.
    e.record(B, S1, 100_000, json!({ "cliSessionId": shared, "lastActivityAt": 2_000 }));
    assert_eq!(compare(&e.ctx(), A, B).unwrap()[S1], CopyStatus::OlderInTarget);
    // With no time noted for leaving, A's last activity bounds it.
    e.record(A, S2, 100_000, json!({ "cliSessionId": new, "priorCliSessionIds": [shared], "lastActivityAt": 5_000 }));
    e.record(B, S2, 900_000, json!({ "cliSessionId": shared, "lastActivityAt": 9_000 }));
    assert_eq!(compare(&e.ctx(), A, B).unwrap()[S2], CopyStatus::NewerInTarget);
}

#[test]
fn opening_a_session_alone_makes_neither_copy_newer() {
    let e = Env::new();
    e.record(A, S1, 100_000, json!({ "title": "t", "lastActivityAt": 5_000, "completedTurns": 20, "lastFocusedAt": 4_000 }));
    e.record(B, S1, 900_000, json!({ "title": "t", "lastActivityAt": 5_000, "completedTurns": 20, "lastFocusedAt": 9_000 }));
    assert_eq!(compare(&e.ctx(), A, B).unwrap()[S1], CopyStatus::Same);
    // A new title is a change: the record written last has it.
    e.record(B, S1, 900_000, json!({ "title": "yeni", "lastActivityAt": 5_000, "completedTurns": 20 }));
    assert_eq!(compare(&e.ctx(), A, B).unwrap()[S1], CopyStatus::NewerInTarget);
}

#[test]
fn comparing_tells_what_copying_would_do() {
    let e = Env::new();
    e.record(A, S1, 200_000, json!({ "title": "same", "bridgeSessionIds": ["a"] }));
    e.record(B, S1, 100_000, json!({ "title": "same", "bridgeSessionIds": ["b"] }));
    let other = "33333333-0000-4000-8000-000000000003";
    let newer = "44444444-0000-4000-8000-000000000004";
    let broken = "55555555-0000-4000-8000-000000000005";
    e.record(A, S2, 100_000, json!({ "title": "absent" }));
    e.record(A, other, 200_000, json!({ "title": "changed" }));
    e.record(B, other, 100_000, json!({ "title": "before" }));
    e.record(A, newer, 100_000, json!({ "title": "before" }));
    e.record(B, newer, 200_000, json!({ "title": "changed" }));
    e.record(A, broken, 100_000, json!({ "title": "fine" }));
    fs::write(e.folder(B).join(format!("local_{broken}.json")), "{ not json").unwrap();
    let status = compare(&e.ctx(), A, B).unwrap();
    assert_eq!(status[S1], CopyStatus::Same);
    assert_eq!(status[S2], CopyStatus::Missing);
    assert_eq!(status[other], CopyStatus::OlderInTarget);
    assert_eq!(status[newer], CopyStatus::NewerInTarget);
    assert_eq!(status[broken], CopyStatus::UnreadableInTarget);
    let plan = plan_copy(&e.ctx(), A, B, &ids(&[S1, broken]), &[]).unwrap();
    assert!(plan.actions.is_empty());
    assert_eq!(plan.skipped.iter().map(|s| s.why).collect::<Vec<_>>(), [Skip::Same, Skip::UnreadableInTarget]);
    assert_eq!(fs::read_to_string(e.folder(B).join(format!("local_{broken}.json"))).unwrap(), "{ not json");
}

#[test]
fn with_claude_open_only_a_new_file_goes_into_its_account() {
    let e = Env::new();
    e.record(A, S1, 200_000, json!({ "title": "new" }));
    e.record(A, S2, 200_000, json!({ "title": "changed" }));
    let before = e.record(B, S2, 100_000, json!({ "title": "before" }));
    let ctx = e.ctx_open(B);
    let (plan, out) = copy(&ctx, A, B, &ids(&[S1, S2]), &[]).unwrap();
    assert_eq!(plan.sessions, ids(&[S1]));
    assert_eq!(plan.skipped[0].why, Skip::ClaudeHasItOpen);
    assert_eq!(out.seeded_while_loaded.values().sum::<usize>(), 1);
    assert_eq!(e.read(B, S1)["title"], "new");
    assert_eq!(serde_json::from_slice::<Value>(&fs::read(before).unwrap()).unwrap()["title"], "before");
}

#[test]
fn an_archived_copy_updates_the_archive_hint() {
    let e = Env::new();
    e.record(A, S1, 100_000, json!({ "isArchived": true }));
    copy(&e.ctx(), A, B, &ids(&[S1]), &[]).unwrap();
    let hint = fs::read_to_string(e.folder(B).join("archived-sessions.idx")).unwrap();
    assert_eq!(hint, format!(r#"{{"v":1,"archived":["local_{S1}"]}}"#));
}

#[test]
fn copying_never_archives_nor_unarchives_a_session_the_target_has() {
    let e = Env::new();
    let other = "33333333-0000-4000-8000-000000000003";
    // Archived in the source, listed in the target: it stays listed there.
    e.record(A, S1, 200_000, json!({ "title": "new", "isArchived": true, "archiveSetAtMs": 150_000 }));
    e.record(B, S1, 100_000, json!({ "title": "old" }));
    // Listed in the source, archived in the target: it stays archived there.
    e.record(A, S2, 200_000, json!({ "title": "new" }));
    e.record(B, S2, 100_000, json!({ "title": "old", "isArchived": true, "archiveSetAtMs": 90_000 }));
    // New to the target: it arrives as archived as its source.
    e.record(A, other, 200_000, json!({ "title": "fresh", "isArchived": true, "archiveSetAtMs": 150_000 }));
    copy(&e.ctx(), A, B, &ids(&[S1, S2, other]), &[]).unwrap();
    let (one, two, fresh) = (e.read(B, S1), e.read(B, S2), e.read(B, other));
    assert_eq!((&one["title"], one.get("isArchived"), one.get("archiveSetAtMs")), (&json!("new"), None, None));
    assert_eq!((&two["title"], &two["isArchived"], &two["archiveSetAtMs"]), (&json!("new"), &json!(true), &json!(90_000)));
    assert_eq!((&fresh["isArchived"], &fresh["archiveSetAtMs"]), (&json!(true), &json!(150_000)));
    let hint = fs::read_to_string(e.folder(B).join("archived-sessions.idx")).unwrap();
    let mut want = [format!("local_{S2}"), format!("local_{other}")];
    want.sort();
    assert_eq!(hint, format!(r#"{{"v":1,"archived":["{}","{}"]}}"#, want[0], want[1]));
}

#[test]
fn only_the_archive_state_differing_is_the_same_session() {
    let e = Env::new();
    e.record(A, S1, 100_000, json!({ "title": "t", "cliSessionId": S1, "lastActivityAt": 5_000, "completedTurns": 2 }));
    e.record(
        B,
        S1,
        900_000,
        json!({ "title": "t", "cliSessionId": S1, "lastActivityAt": 5_000, "completedTurns": 2, "isArchived": true }),
    );
    assert_eq!(compare(&e.ctx(), A, B).unwrap()[S1], CopyStatus::Same);
}

fn a_project(children: &[(&str, Option<&str>)]) -> Group {
    Group {
        channel: "chan_01AAAAAAAAAAAAAAAAAAAAAA".into(),
        title: "[project] Deneme".into(),
        cwd: "/work".into(),
        note: "[Not]".into(),
        messages: vec![
            Message { role: "user".into(), at_ms: Some(1_000), text: "Soru".into() },
            Message { role: "assistant".into(), at_ms: Some(2_000), text: "Yanıt".into() },
        ],
        children: children.iter().map(|(id, name)| (id.to_string(), name.map(str::to_string))).collect(),
    }
}

#[test]
fn project_threads_go_under_a_session_standing_for_their_project() {
    let e = Env::new();
    let (s3, s4) = ("33333333-0000-4000-8000-000000000003", "44444444-0000-4000-8000-000000000004");
    for id in [S1, S2, s3, s4] {
        e.record(A, id, 100_000, json!({ "title": "eski ad" }));
    }
    let stand_in = project_group::session_id(B, "chan_01AAAAAAAAAAAAAAAAAAAAAA");
    // S3 went over before, on its own.
    copy(&e.ctx(), A, B, &ids(&[s3]), &[]).unwrap();
    assert!(e.read(B, s3).get("displayParentSessionId").is_none());

    let (plan, out) = copy(&e.ctx(), A, B, &ids(&[S1, s3]), &[a_project(&[(S1, Some("Yeni ad")), (s3, None)])]).unwrap();
    assert!(out.errors.is_empty(), "{:?}", out.errors);
    assert_eq!(plan.placeholders, vec![stand_in.clone()]);
    let made = e.read(B, &stand_in);
    assert_eq!((&made["title"], &made["titleSource"], &made["cwd"]), (&json!("[project] Deneme"), &json!("user"), &json!("/work")));
    let history = fs::read_to_string(e.root.join("projects/-work").join(format!("{stand_in}.jsonl"))).unwrap();
    assert!(history.contains("[Not]") && history.contains("Yanıt") && history.contains("custom-title"));
    let one = e.read(B, S1);
    assert_eq!((&one["displayParentSessionId"], &one["title"]), (&json!(format!("local_{stand_in}")), &json!("Yeni ad")));
    // The copy made before goes under it too, keeping its own title.
    let three = e.read(B, s3);
    assert_eq!((&three["displayParentSessionId"], &three["title"]), (&json!(format!("local_{stand_in}")), &json!("eski ad")));
    // The source keeps everything as it was.
    assert!(e.read(A, S1).get("displayParentSessionId").is_none());
    assert_eq!(e.read(A, S1)["title"], "eski ad");

    // A second copy finds the same session.
    let (plan, _) = copy(&e.ctx(), A, B, &ids(&[S2]), &[a_project(&[(S2, None)])]).unwrap();
    assert!(plan.placeholders.is_empty());
    assert_eq!(e.read(B, S2)["displayParentSessionId"], json!(format!("local_{stand_in}")));

    // Deleted there, it is not made again and the threads go over on their own.
    fs::remove_file(e.folder(B).join(format!("local_{stand_in}.json"))).unwrap();
    fs::write(e.folder(B).join(format!("deleted_{stand_in}")), "200000").unwrap();
    let (plan, _) = copy(&e.ctx(), A, B, &ids(&[s4]), &[a_project(&[(s4, Some("Yeni"))])]).unwrap();
    assert!(plan.placeholders.is_empty());
    assert!(!e.folder(B).join(format!("local_{stand_in}.json")).exists());
    let four = e.read(B, s4);
    assert!(four.get("displayParentSessionId").is_none() && four["title"] == "eski ad");
}

#[test]
fn only_unlisted_transcripts_are_offered_from_the_terminal() {
    let e = Env::new();
    e.record(A, S1, 100_000, json!({ "priorCliSessionIds": [S2] }));
    e.transcript(S1, Some("/w"), "listed");
    e.transcript(S2, Some("/w"), "listed through an earlier id");
    let free = "33333333-0000-4000-8000-000000000003";
    e.transcript(free, Some("/w"), "not listed");
    fs::write(e.folder(B).join(format!("deleted_{free}")), "500000").unwrap();
    let found = terminal::scan(&e.ctx());
    assert_eq!(found.iter().map(|s| s.id.as_str()).collect::<Vec<_>>(), [free]);
    assert_eq!(found[0].title.as_deref(), Some("not listed"));
    assert!(found[0].deleted_somewhere && found[0].has_conversation);
}

#[test]
fn the_terminal_login_comes_from_claude_codes_own_file() {
    let e = Env::new();
    assert_eq!(terminal::login(&e.ctx()), None);
    let acct = A.split('/').next().unwrap();
    fs::write(
        e.root.join("claude.json"),
        json!({ "oauthAccount": { "accountUuid": acct, "emailAddress": "a@b.c" } }).to_string(),
    )
    .unwrap();
    let login = terminal::login(&e.ctx()).unwrap();
    assert_eq!((login.account.as_str(), login.email.as_deref(), login.org), (acct, Some("a@b.c"), None));
}

#[test]
fn what_could_not_be_written_is_not_counted_as_copied() {
    let e = Env::new();
    e.record(A, S1, 200_000, json!({ "title": "new" }));
    e.record(B, S1, 100_000, json!({ "title": "old" }));
    let ctx = e.ctx();
    let plan = plan_copy(&ctx, A, B, &ids(&[S1]), &[]).unwrap();
    // The target changes between the plan and the write.
    e.record(B, S1, 150_000, json!({ "title": "changed" }));
    let out = cc_same_core::apply::apply_manual(&ctx, &plan.actions, "copy").unwrap();
    assert!(cc_same_core::sessions::written_sessions(&out).is_empty());
    assert_eq!(e.read(B, S1)["title"], "changed");
}

#[test]
fn branches_a_rewind_left_are_not_offered_from_the_terminal() {
    let e = Env::new();
    e.record(A, S1, 100_000, json!({ "rewindEdges": [{ "parent": S2, "child": S1 }] }));
    e.transcript(S2, Some("/w"), "a branch of a listed session");
    assert!(terminal::scan(&e.ctx()).is_empty());
}

