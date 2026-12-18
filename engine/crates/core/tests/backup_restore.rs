//! Taking sessions out of a backup in the layout the app writes (its zip, unpacked). Temporary folders
//! and hand-written transcripts; nothing touches real data.

use cc_same_core::backup_restore::{self, HereState};
use cc_same_core::sessions::CopyStatus;
use cc_same_core::{snapshot, Config, Ctx, FakeDesktop, LogSink, Paths};
use serde_json::{json, Value};
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};

const ACCT: &str = "aaaaaaaa-0000-4000-8000-000000000001";
const ORG: &str = "0a0a0a0a-0000-4000-8000-000000000001";
const OTHER_ACCT: &str = "bbbbbbbb-0000-4000-8000-000000000002";
const OTHER_ORG: &str = "0b0b0b0b-0000-4000-8000-000000000002";
const S1: &str = "11111111-0000-4000-8000-000000000001";
const S2: &str = "22222222-0000-4000-8000-000000000002";
const FOLDER: &str = "-work-site";
const CWD: &str = "/work/site";

const T1: &str = "2026-10-01T10:01:00.000Z";
const T2: &str = "2026-10-01T10:02:00.000Z";
const T3: &str = "2026-10-01T10:03:00.000Z";
const T4: &str = "2026-10-01T10:04:00.000Z";

struct Home {
    _tmp: tempfile::TempDir,
    root: PathBuf,
    ctx: Ctx,
}

fn home() -> Home {
    let tmp = tempfile::tempdir().unwrap();
    let root = fs::canonicalize(tmp.path()).unwrap();
    let mut paths = Paths::new(root.join("Claude"), root.join("state"));
    paths.desktop_logs = root.join("logs");
    paths.projects = vec![root.join("claude").join("projects")];
    paths.claude_json = root.join("claude.json");
    paths.claude_settings = root.join("claude").join("settings.json");
    paths.managed_settings = root.join("managed");
    paths.home = root.clone();
    fs::create_dir_all(&paths.desktop_logs).unwrap();
    fs::create_dir_all(root.join("claude/projects").join(FOLDER)).unwrap();
    fs::create_dir_all(root.join("Claude/claude-code-sessions").join(ACCT).join(ORG)).unwrap();
    let ctx = Ctx::new(paths, Config::default(), FakeDesktop { running: Some(false), active: None }, LogSink::Silent);
    Home { _tmp: tmp, root, ctx }
}

impl Home {
    fn with_running(&self, running: bool) -> Ctx {
        Ctx::new(
            self.ctx.paths.clone(),
            Config::default(),
            FakeDesktop { running: Some(running), active: None },
            LogSink::Silent,
        )
    }

    fn transcript(&self, id: &str) -> PathBuf {
        self.root.join("claude/projects").join(FOLDER).join(format!("{id}.jsonl"))
    }

    fn append(&self, id: &str, lines: &[Value]) {
        let path = self.transcript(id);
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        let mut file = fs::File::options().create(true).append(true).open(path).unwrap();
        for line in lines {
            writeln!(file, "{line}").unwrap();
        }
    }

    fn folder(&self, acct: &str, org: &str) -> PathBuf {
        self.root.join("Claude/claude-code-sessions").join(acct).join(org)
    }

    fn record(&self, id: &str, fields: Value) -> PathBuf {
        let mut body = json!({ "sessionId": format!("local_{id}"), "cliSessionId": id, "cwd": CWD, "title": format!("Session {id}") });
        for (key, value) in fields.as_object().unwrap() {
            body[key] = value.clone();
        }
        let path = self.folder(ACCT, ORG).join(format!("local_{id}.json"));
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(&path, body.to_string()).unwrap();
        path
    }

    fn backups(&self) -> PathBuf {
        self.root.join("backups")
    }

    fn snapshots(&self) -> usize {
        snapshot::list(&self.ctx).len()
    }

    fn open_session(&self, id: &str) {
        let sessions = self.root.join("claude/sessions");
        fs::create_dir_all(&sessions).unwrap();
        let me = std::process::id();
        fs::write(sessions.join(format!("{me}.json")), json!({ "pid": me, "sessionId": id }).to_string()).unwrap();
    }
}

fn prompt(uuid: &str, parent: Option<&str>, text: &str, at: &str) -> Value {
    json!({ "type": "user", "uuid": uuid, "parentUuid": parent, "timestamp": at, "cwd": CWD, "entrypoint": "claude-desktop",
            "message": { "role": "user", "content": text } })
}

fn answer(uuid: &str, parent: Option<&str>, text: &str, at: &str) -> Value {
    json!({ "type": "assistant", "uuid": uuid, "parentUuid": parent, "timestamp": at, "cwd": CWD,
            "message": { "role": "assistant", "id": format!("m-{uuid}"), "model": "claude-opus-5-5", "content": [{ "type": "text", "text": text }] } })
}

fn a_conversation(home: &Home, id: &str) {
    home.append(
        id,
        &[
            prompt(&format!("{id}-u"), None, "Dosya işi nasıl gidiyor?", T1),
            answer(&format!("{id}-a"), Some(&format!("{id}-u")), "İyi gidiyor.", T2),
        ],
    );
}

/// A backup as the app's zip holds it once unpacked: the account's records and their transcripts.
fn a_backup(home: &Home) -> String {
    let id = "claude-session-backup".to_string();
    let backup = home.backups().join(&id);
    let records = backup.join("app-support/claude-code-sessions").join(ACCT).join(ORG);
    let transcripts = backup.join("dot-claude/projects").join(FOLDER);
    fs::create_dir_all(&records).unwrap();
    fs::create_dir_all(&transcripts).unwrap();
    for entry in fs::read_dir(home.folder(ACCT, ORG)).unwrap().flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with("local_") {
            fs::copy(entry.path(), records.join(&name)).unwrap();
            let data: Value = serde_json::from_slice(&fs::read(entry.path()).unwrap()).unwrap();
            let cli = data["cliSessionId"].as_str().unwrap();
            if home.transcript(cli).is_file() {
                fs::copy(home.transcript(cli), transcripts.join(format!("{cli}.jsonl"))).unwrap();
            }
        }
    }
    fs::write(backup.join("manifest.json"), json!({ "format": 1 }).to_string()).unwrap();
    id
}

fn find_named(dir: &Path, name: &str, out: &mut Vec<PathBuf>) {
    for entry in fs::read_dir(dir).into_iter().flatten().flatten() {
        if entry.path().is_dir() {
            find_named(&entry.path(), name, out);
        } else if entry.file_name().to_string_lossy() == name {
            out.push(entry.path());
        }
    }
}

#[test]
fn one_session_comes_out_of_a_backup_with_its_transcript() {
    let home = home();
    a_conversation(&home, S1);
    home.record(S1, json!({ "title": "Geri gelecek", "isArchived": false, "bridgeSessionIds": ["mine"] }));
    a_conversation(&home, S2);
    home.record(S2, json!({}));
    let id = a_backup(&home);
    // It goes.
    let record = home.folder(ACCT, ORG).join(format!("local_{S1}.json"));
    fs::remove_file(&record).unwrap();
    fs::remove_file(home.transcript(S1)).unwrap();

    let sessions = backup_restore::backup_sessions(&home.ctx, &home.backups(), &id).unwrap();
    let gone = sessions.iter().find(|s| s.id == S1).unwrap();
    assert_eq!(gone.here, HereState::Missing);
    assert!(gone.in_backup);
    assert_eq!(gone.title.as_deref(), Some("Geri gelecek"));
    assert_eq!(sessions.iter().find(|s| s.id == S2).unwrap().here, HereState::Here);

    let to = format!("{ACCT}/{ORG}");
    let plan = backup_restore::restore_plan(&home.ctx, &home.backups(), &id, S1, &to, false, false).unwrap();
    assert_eq!(plan.blocked, None);
    assert!(plan.writes_record);
    assert_eq!(plan.copies, 1);
    assert!(plan.transcripts[0].in_backup && !plan.transcripts[0].exists_here);

    let before = home.snapshots();
    let done = backup_restore::restore_session(&home.ctx, &home.backups(), &id, S1, &to, false, false).unwrap();
    assert!(done.wrote_record);
    assert_eq!(done.transcripts, 1);
    assert!(done.errors.is_empty());
    assert!(home.snapshots() > before);
    assert!(home.transcript(S1).is_file());
    let back: Value = serde_json::from_slice(&fs::read(&record).unwrap()).unwrap();
    assert_eq!(back["title"], "Geri gelecek");
    assert!(back.get("bridgeSessionIds").is_none(), "account-bound fields do not come along");
}

#[test]
fn a_session_comes_out_into_another_account_too() {
    let home = home();
    a_conversation(&home, S1);
    home.record(S1, json!({}));
    let id = a_backup(&home);
    fs::create_dir_all(home.folder(OTHER_ACCT, OTHER_ORG)).unwrap();
    let to = format!("{OTHER_ACCT}/{OTHER_ORG}");
    let done = backup_restore::restore_session(&home.ctx, &home.backups(), &id, S1, &to, false, false).unwrap();
    assert!(done.wrote_record);
    assert_eq!(done.transcripts, 0, "its transcript is there already");
    assert!(home.folder(OTHER_ACCT, OTHER_ORG).join(format!("local_{S1}.json")).is_file());
}

#[test]
fn what_is_there_stays() {
    let home = home();
    a_conversation(&home, S1);
    home.record(S1, json!({ "title": "Eski başlık" }));
    let id = a_backup(&home);
    home.record(S1, json!({ "title": "Yeni başlık" }));
    home.append(
        S1,
        &[prompt("u2", Some(&format!("{S1}-a")), "son soru", T3), answer("a2", Some("u2"), "son yanıt", T4)],
    );
    let record = home.folder(ACCT, ORG).join(format!("local_{S1}.json"));
    let record_now = fs::read(&record).unwrap();
    let transcript_now = fs::read(home.transcript(S1)).unwrap();

    let to = format!("{ACCT}/{ORG}");
    let plan = backup_restore::restore_plan(&home.ctx, &home.backups(), &id, S1, &to, false, false).unwrap();
    assert_eq!(plan.blocked.as_deref(), Some("nothing"));
    assert!(plan.transcripts[0].exists_here);
    assert!(backup_restore::restore_session(&home.ctx, &home.backups(), &id, S1, &to, false, false).is_err());
    assert_eq!(fs::read(&record).unwrap(), record_now);
    assert_eq!(fs::read(home.transcript(S1)).unwrap(), transcript_now);
}

#[test]
fn restoring_from_a_backup_waits_for_claude_to_close() {
    let home = home();
    a_conversation(&home, S1);
    home.record(S1, json!({}));
    let id = a_backup(&home);
    let record = home.folder(ACCT, ORG).join(format!("local_{S1}.json"));
    fs::remove_file(&record).unwrap();
    let to = format!("{ACCT}/{ORG}");
    let error = backup_restore::restore_session(&home.with_running(true), &home.backups(), &id, S1, &to, false, false).unwrap_err();
    assert!(error.downcast_ref::<cc_same_core::desktop::NotReady>().is_some());
    assert!(!record.exists());
}

#[test]
fn an_open_session_stays_out_of_a_restore() {
    let home = home();
    a_conversation(&home, S1);
    home.record(S1, json!({}));
    let id = a_backup(&home);
    let record = home.folder(ACCT, ORG).join(format!("local_{S1}.json"));
    fs::remove_file(&record).unwrap();
    home.open_session(S1);
    let to = format!("{ACCT}/{ORG}");
    assert_eq!(
        backup_restore::restore_plan(&home.ctx, &home.backups(), &id, S1, &to, false, false).unwrap().blocked.as_deref(),
        Some("open")
    );
    assert!(backup_restore::restore_session(&home.ctx, &home.backups(), &id, S1, &to, false, false).is_err());
    assert!(!record.exists());
}

#[test]
fn a_deletion_mark_goes_so_that_the_session_does_not_go_again() {
    let home = home();
    a_conversation(&home, S1);
    home.record(S1, json!({}));
    let id = a_backup(&home);
    let record = home.folder(ACCT, ORG).join(format!("local_{S1}.json"));
    fs::remove_file(&record).unwrap();
    let mark = home.folder(ACCT, ORG).join(format!("deleted_{S1}"));
    let later = chrono::Utc::now().timestamp_millis() + 60_000;
    fs::write(&mark, later.to_string()).unwrap();
    let to = format!("{ACCT}/{ORG}");
    let plan = backup_restore::restore_plan(&home.ctx, &home.backups(), &id, S1, &to, false, false).unwrap();
    assert_eq!(plan.markers, 1);
    backup_restore::restore_session(&home.ctx, &home.backups(), &id, S1, &to, false, false).unwrap();
    assert!(!mark.exists());
    let mut trashed = Vec::new();
    find_named(&home.ctx.paths.trash_dir(), &format!("deleted_{S1}"), &mut trashed);
    assert_eq!(trashed.len(), 1, "it lies in the trash");
    let mtime =
        fs::metadata(&record).unwrap().modified().unwrap().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis()
            as i64;
    assert!(mtime > later, "it comes out newer than the mark");
}

#[test]
fn a_backup_that_cannot_bring_the_transcript_says_so() {
    let home = home();
    let backup = home.backups().join("2026-10-30_210111-before-sync");
    let folder = backup.join("claude-code-sessions").join(ACCT).join(ORG);
    fs::create_dir_all(&folder).unwrap();
    fs::write(
        folder.join(format!("local_{S1}.json")),
        json!({ "sessionId": format!("local_{S1}"), "cliSessionId": S1 }).to_string(),
    )
    .unwrap();
    let sessions = backup_restore::backup_sessions(&home.ctx, &home.backups(), "2026-10-30_210111-before-sync").unwrap();
    assert!(!sessions[0].in_backup);
    let to = format!("{ACCT}/{ORG}");
    let plan = backup_restore::restore_plan(&home.ctx, &home.backups(), "2026-10-30_210111-before-sync", S1, &to, false, false).unwrap();
    assert_eq!(plan.blocked.as_deref(), Some("notInBackup"));
    assert!(backup_restore::restore_session(&home.ctx, &home.backups(), "2026-10-30_210111-before-sync", S1, &to, false, false).is_err());
    assert!(backup_restore::backup_sessions(&home.ctx, &home.backups(), "../outside").is_err());
}

#[test]
fn a_transcript_id_from_a_backup_stays_inside_it() {
    let home = home();
    let backup = home.backups().join("odd");
    let records = backup.join("app-support/claude-code-sessions").join(ACCT).join(ORG);
    fs::create_dir_all(&records).unwrap();
    fs::create_dir_all(backup.join("dot-claude/projects").join(FOLDER)).unwrap();
    // `dot-claude/projects/<folder>/../../../../outside.jsonl` lies beside the backups, in none of them.
    fs::write(home.backups().join("outside.jsonl"), "{}\n").unwrap();
    let record = json!({ "sessionId": format!("local_{S1}"), "cliSessionId": "../../../../outside", "cwd": CWD });
    fs::write(records.join(format!("local_{S1}.json")), record.to_string()).unwrap();
    let sessions = backup_restore::backup_sessions(&home.ctx, &home.backups(), "odd").unwrap();
    assert_eq!(sessions.len(), 1);
    assert!(!sessions[0].in_backup);
}

#[test]
fn an_archived_session_comes_back_archived_and_the_archive_hint_names_it() {
    let home = home();
    a_conversation(&home, S1);
    home.record(S1, json!({ "isArchived": true, "archiveSetAtMs": 1_000 }));
    a_conversation(&home, S2);
    home.record(S2, json!({}));
    let id = a_backup(&home);
    fs::remove_file(home.folder(ACCT, ORG).join(format!("local_{S1}.json"))).unwrap();
    let to = format!("{ACCT}/{ORG}");
    backup_restore::restore_session(&home.ctx, &home.backups(), &id, S1, &to, false, false).unwrap();
    let back: Value =
        serde_json::from_slice(&fs::read(home.folder(ACCT, ORG).join(format!("local_{S1}.json"))).unwrap()).unwrap();
    assert_eq!(back["isArchived"], true);
    let hint = fs::read_to_string(home.folder(ACCT, ORG).join("archived-sessions.idx")).unwrap();
    assert_eq!(hint, format!(r#"{{"v":1,"archived":["local_{S1}"]}}"#));
}

#[test]
fn a_transcript_moved_into_a_project_and_linked_back_counts_as_here() {
    let home = home();
    a_conversation(&home, S1);
    home.record(S1, json!({}));
    let id = a_backup(&home);
    // The transcript moves into a project inside the home folder; a link stays where Claude Code looks.
    let kept = home.root.join("work/.claude/sessions").join(FOLDER);
    fs::create_dir_all(&kept).unwrap();
    let moved = kept.join(format!("{S1}.jsonl"));
    fs::rename(home.transcript(S1), &moved).unwrap();
    std::os::unix::fs::symlink(&moved, home.transcript(S1)).unwrap();
    let before = fs::read(&moved).unwrap();
    fs::remove_file(home.folder(ACCT, ORG).join(format!("local_{S1}.json"))).unwrap();

    let to = format!("{ACCT}/{ORG}");
    let plan = backup_restore::restore_plan(&home.ctx, &home.backups(), &id, S1, &to, false, false).unwrap();
    assert!(plan.transcripts[0].exists_here, "the linked transcript is here");
    assert_eq!(plan.copies, 0);
    let done = backup_restore::restore_session(&home.ctx, &home.backups(), &id, S1, &to, false, false).unwrap();
    assert!(done.wrote_record);
    assert_eq!(done.transcripts, 0, "nothing is written over the link");
    assert!(fs::symlink_metadata(home.transcript(S1)).unwrap().file_type().is_symlink());
    assert_eq!(fs::read(&moved).unwrap(), before);
}

fn lines(home: &Home, id: &str) -> usize {
    fs::read_to_string(home.transcript(id)).unwrap().lines().count()
}

#[test]
fn a_session_gone_further_in_the_backup_is_brought_up_to_it_with_update() {
    let home = home();
    // The backup: the conversation four lines on, under a new title.
    a_conversation(&home, S1);
    home.append(S1, &[prompt("u2", Some(&format!("{S1}-a")), "Devam", T3), answer("a2", Some("u2"), "Tamam", T4)]);
    home.record(S1, json!({ "title": "Orada sürdü", "completedTurns": 2, "lastActivityAt": 4_000 }));
    let id = a_backup(&home);
    // Here it stopped two lines in, archived, with this account's own bridge.
    fs::write(home.transcript(S1), "").unwrap();
    a_conversation(&home, S1);
    let here_record = home.record(S1, json!({ "title": "Burada kaldı", "completedTurns": 1, "lastActivityAt": 2_000,
                                             "isArchived": true, "bridgeSessionIds": ["bu hesap"] }));
    let to = format!("{ACCT}/{ORG}");
    let status = backup_restore::compare(&home.ctx, &home.backups(), &id, &to).unwrap();
    assert_eq!(status[S1], CopyStatus::OlderInTarget, "the backup's copy is further on");

    // Without --update nothing is written over.
    let plan = backup_restore::restore_plan(&home.ctx, &home.backups(), &id, S1, &to, false, false).unwrap();
    assert_eq!(plan.blocked.as_deref(), Some("nothing"));

    let plan = backup_restore::restore_plan(&home.ctx, &home.backups(), &id, S1, &to, true, false).unwrap();
    assert!(plan.updates_record && plan.extends == 1 && plan.blocked.is_none(), "{plan:?}");
    let done = backup_restore::restore_session(&home.ctx, &home.backups(), &id, S1, &to, true, false).unwrap();
    assert!(done.wrote_record && done.extended == 1, "{done:?}");
    assert_eq!(lines(&home, S1), 4);
    let back: Value = serde_json::from_slice(&fs::read(&here_record).unwrap()).unwrap();
    assert_eq!(back["title"], "Orada sürdü");
    assert_eq!(back["isArchived"], true, "the archive state here stays");
    assert_eq!(back["bridgeSessionIds"], json!(["bu hesap"]), "the account's own fields stay");
}

#[test]
fn a_transcript_gone_on_both_ways_is_not_written_over() {
    let home = home();
    a_conversation(&home, S1);
    home.append(S1, &[prompt("u2", Some(&format!("{S1}-a")), "Orada", T3)]);
    home.record(S1, json!({ "completedTurns": 2, "lastActivityAt": 4_000 }));
    let id = a_backup(&home);
    // Here it went on its own way.
    fs::write(home.transcript(S1), "").unwrap();
    a_conversation(&home, S1);
    home.append(S1, &[prompt("u3", Some(&format!("{S1}-a")), "Burada başka", T3), answer("a3", Some("u3"), "Evet", T4)]);
    home.record(S1, json!({ "completedTurns": 2, "lastActivityAt": 3_000 }));
    let before = fs::read(home.transcript(S1)).unwrap();
    let to = format!("{ACCT}/{ORG}");
    let plan = backup_restore::restore_plan(&home.ctx, &home.backups(), &id, S1, &to, true, false).unwrap();
    assert_eq!(plan.extends, 0);
    backup_restore::restore_session(&home.ctx, &home.backups(), &id, S1, &to, true, false).unwrap();
    assert_eq!(fs::read(home.transcript(S1)).unwrap(), before, "a transcript is only replaced by one adding to it");
}

// ------------------------------------------------------------------- a backup from a Mac with another home

const OLD_HOME: &str = "/Users/eskikullanici";
const OLD_CWD: &str = "/Users/eskikullanici/work/site";
const OLD_FOLDER: &str = "-Users-eskikullanici-work-site";

/// Claude Code's project folder name for this test home's `work/site`.
fn new_folder(home: &Home) -> String {
    cc_same_core::home_remap::folder_name(&format!("{}/work/site", home.root.display()))
}

/// A backup taken on another Mac whose user was `eskikullanici`: S1, and S2 under it.
fn a_backup_from_another_home(home: &Home) -> String {
    let id = "claude-session-backup".to_string();
    let backup = home.backups().join(&id);
    let records = backup.join("app-support/claude-code-sessions").join(ACCT).join(ORG);
    let transcripts = backup.join("dot-claude/projects").join(OLD_FOLDER);
    fs::create_dir_all(&records).unwrap();
    fs::create_dir_all(&transcripts).unwrap();
    for (session, parent) in [(S1, None), (S2, Some(S1))] {
        let mut body = json!({
            "sessionId": format!("local_{session}"), "cliSessionId": session, "title": format!("Eski evden {session}"),
            "cwd": OLD_CWD, "originCwd": OLD_CWD, "folderPlace": { "cwd": OLD_CWD, "realPath": OLD_CWD },
            "shellFolders": [OLD_CWD, "/tmp/elsewhere"], "completedTurns": 1, "lastActivityAt": 1_790_000_000_000i64,
        });
        if let Some(parent) = parent {
            body["displayParentSessionId"] = json!(format!("local_{parent}"));
        }
        fs::write(records.join(format!("local_{session}.json")), body.to_string()).unwrap();
        let lines = [prompt(&format!("{session}-u"), None, "Merhaba", T1), answer(&format!("{session}-a"), Some(&format!("{session}-u")), "Selam", T2)];
        let text: String = lines.iter().map(|line| format!("{}\n", line.to_string().replace(CWD, OLD_CWD))).collect();
        fs::write(transcripts.join(format!("{session}.jsonl")), text).unwrap();
    }
    fs::write(backup.join("manifest.json"), json!({ "format": 1 }).to_string()).unwrap();
    id
}

fn record_here(home: &Home, id: &str) -> Value {
    serde_json::from_slice(&fs::read(home.folder(ACCT, ORG).join(format!("local_{id}.json"))).unwrap()).unwrap()
}

#[test]
fn a_backup_from_another_home_comes_back_under_this_one() {
    let home = home();
    let id = a_backup_from_another_home(&home);
    let to = format!("{ACCT}/{ORG}");
    let here = home.root.display().to_string();
    let plan = backup_restore::restore_plan(&home.ctx, &home.backups(), &id, S2, &to, false, false).unwrap();
    assert_eq!(plan.home_from.as_deref(), Some(OLD_HOME));
    assert_eq!(plan.home_to.as_deref(), Some(here.as_str()));
    assert_eq!(plan.transcripts[0].folder.as_deref(), Some(new_folder(&home).as_str()));
    for session in [S1, S2] {
        backup_restore::restore_session(&home.ctx, &home.backups(), &id, session, &to, false, false).unwrap();
        let back = record_here(&home, session);
        assert_eq!(back["cwd"], format!("{here}/work/site"));
        assert_eq!(back["originCwd"], format!("{here}/work/site"));
        assert_eq!(back["folderPlace"]["realPath"], format!("{here}/work/site"));
        assert_eq!(back["shellFolders"], json!([format!("{here}/work/site"), "/tmp/elsewhere"]));
        // Where Claude Code looks for it under this home, as a real file.
        let placed = home.root.join("claude/projects").join(new_folder(&home)).join(format!("{session}.jsonl"));
        assert!(fs::symlink_metadata(&placed).unwrap().file_type().is_file(), "{}", placed.display());
        assert!(!home.root.join("claude/projects").join(OLD_FOLDER).exists());
    }
    // The sub-session stays under its parent.
    assert_eq!(record_here(&home, S2)["displayParentSessionId"], format!("local_{S1}"));
}

#[test]
fn restored_before_with_the_old_home_it_is_brought_over_and_can_come_out_of_the_archive() {
    let home = home();
    let id = a_backup_from_another_home(&home);
    let to = format!("{ACCT}/{ORG}");
    let here = home.root.display().to_string();
    // As a restore without bringing paths over left them, then Claude archived both when the folder was chosen again.
    let backed_up = home.backups().join(&id).join("app-support/claude-code-sessions").join(ACCT).join(ORG);
    let old_place = home.root.join("claude/projects").join(OLD_FOLDER);
    fs::create_dir_all(&old_place).unwrap();
    for session in [S1, S2] {
        let mut record: Value =
            serde_json::from_slice(&fs::read(backed_up.join(format!("local_{session}.json"))).unwrap()).unwrap();
        record["isArchived"] = json!(true);
        record["archiveSetAtMs"] = json!(1_790_000_100_000i64);
        fs::write(home.folder(ACCT, ORG).join(format!("local_{session}.json")), record.to_string()).unwrap();
        fs::copy(home.backups().join(&id).join("dot-claude/projects").join(OLD_FOLDER).join(format!("{session}.jsonl")),
                 old_place.join(format!("{session}.jsonl"))).unwrap();
    }
    fs::write(home.folder(ACCT, ORG).join("archived-sessions.idx"),
              format!(r#"{{"v":1,"archived":["local_{S1}","local_{S2}"]}}"#)).unwrap();

    // The same conversation, but still under the old home: behind the backup's.
    let statuses = backup_restore::compare(&home.ctx, &home.backups(), &id, &to).unwrap();
    assert_eq!(statuses[S1], CopyStatus::OlderInTarget);
    assert_eq!(statuses[S2], CopyStatus::OlderInTarget);

    let plan = backup_restore::restore_plan(&home.ctx, &home.backups(), &id, S1, &to, true, true).unwrap();
    assert!(plan.updates_record && plan.unarchives);
    assert!(plan.transcripts[0].elsewhere && !plan.transcripts[0].exists_here);
    backup_restore::restore_session(&home.ctx, &home.backups(), &id, S1, &to, true, true).unwrap();
    // S2 without bringing it out: paths come over, the archive stays.
    backup_restore::restore_session(&home.ctx, &home.backups(), &id, S2, &to, true, false).unwrap();

    let s1 = record_here(&home, S1);
    assert_eq!(s1["cwd"], format!("{here}/work/site"));
    assert_ne!(s1["isArchived"], true);
    let s2 = record_here(&home, S2);
    assert_eq!(s2["cwd"], format!("{here}/work/site"));
    assert_eq!(s2["isArchived"], true);
    assert_eq!(s2["displayParentSessionId"], format!("local_{S1}"));
    let hint = fs::read_to_string(home.folder(ACCT, ORG).join("archived-sessions.idx")).unwrap();
    assert_eq!(hint, format!(r#"{{"v":1,"archived":["local_{S2}"]}}"#));
    for session in [S1, S2] {
        let placed = home.root.join("claude/projects").join(new_folder(&home)).join(format!("{session}.jsonl"));
        assert!(fs::symlink_metadata(&placed).unwrap().file_type().is_file());
        // Nothing is deleted: the copy in the old home's folder stays.
        assert!(old_place.join(format!("{session}.jsonl")).is_file());
    }
    // Restoring once more finds nothing to do.
    let again = backup_restore::restore_plan(&home.ctx, &home.backups(), &id, S1, &to, true, true).unwrap();
    assert_eq!(again.blocked.as_deref(), Some("nothing"));
}
