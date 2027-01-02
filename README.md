<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/en/overview-dark.png">
    <img src="docs/screenshots/en/overview.png" alt="Every Mac in sync: MacBook Air, Mac mini and MacBook Pro connected to one private Git repo, your backup. Only new messages are sent, you choose the accounts for each session, your full history stays in your repo." width="880">
  </picture>
</p>

<h1 align="center">Claude Git Sync</h1>

<p align="center">
  <b>Sync Claude Code sessions across your Macs and Claude accounts through a private Git repository you own.</b><br>
  Native macOS menu bar app · GitHub, GitLab or any Git server · Apple silicon and Intel · macOS 26 or later
</p>

<p align="center">
  <a href="https://github.com/sefagurel/claude-git-sync/releases/latest"><b>Download</b></a> ·
  <a href="#getting-started">Getting started</a> ·
  <a href="#features">Features</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="README.tr.md">Türkçe</a>
</p>

Claude Git Sync keeps your Claude Code sessions (the conversations you have in the Claude Desktop app and in the terminal)
identical on every Mac you use, and lets you choose which of your Claude accounts lists each session. Everything goes
through a private Git repository that you own, so the repository is also a complete backup of your conversation history.

<p align="center">
  <img src="docs/screenshots/en/main.png" alt="Claude Git Sync main window: every Claude Code session is a row, every Claude account is a column" width="880">
</p>

> **Unofficial.** Claude Git Sync is an independent open-source project. It is not affiliated with, endorsed by or
> supported by Anthropic. "Claude" is a trademark of Anthropic.

## Why

- You work on more than one Mac and want to continue a session where you left off on the other one.
- You use more than one Claude account (for example personal and work) and want the same session in both.
- You want a backup of your Claude Code history that lives in a repository you control.

## Highlights

- **Incremental, append-only sync.** When a conversation grows, only the new part is uploaded, and your other Macs
  download only that part. Nothing is compressed or rewritten.
- **Every Claude account is a column.** Tick a box to show a session in an account, untick it to take it out of that
  account's list. The conversation itself is stored once.
- **One session everywhere.** The title, archive state, pin and parent/sub-session links stay the same in every account
  and on every Mac.
- **No message is lost.** If a conversation continued on two Macs, both versions are kept: the newer one stays and the
  other becomes a separate session.
- **Your repository is a backup.** Nothing is ever deleted from it on its own; there are no force pushes and the
  history is never rewritten.
- **Check before you sync.** A dry run shows row by row what the next sync would push, pull, fork or create.
- **Native and private.** A SwiftUI app with a menu bar window, English and Turkish interface, light and dark
  appearance. No telemetry and no accounts: the only network traffic is `git` and the GitHub CLI talking to your
  repository.

## Install

1. Download the DMG from the [latest release](https://github.com/sefagurel/claude-git-sync/releases/latest).
2. Open it and drag **Claude Git Sync** into **Applications**.
3. Open the app. It lives in the menu bar and also has a main window.

The app is signed with a Developer ID certificate and notarized by Apple, so it opens like any other app.

It keeps itself up to date. When it starts, when the Mac wakes and every five minutes it looks for a new release on
GitHub. It downloads it, checks that it is signed by the same developer and notarized by Apple, and installs it when no
sync is running, no change is waiting to be applied and you aren't using the window; then it opens again. The previous
version is kept in `~/.local/share/claude-git-sync/update/previous/`. Builds you make yourself don't update themselves. Turn off
**Update by itself** in Settings to update on your own.

Or install it with [Homebrew](https://brew.sh):

```bash
brew install --cask sefagurel/tap/claude-git-sync
```

After that the app updates itself.

### Requirements

- macOS 26 or later, on Apple silicon or Intel.
- Claude Desktop and/or Claude Code.
- `git`, which comes with the Xcode command line tools: `xcode-select --install`.
- For a GitHub repository: the GitHub CLI, signed in: `brew install gh`, then `gh auth login`.
- For another Git server: access over HTTPS (credentials in the macOS Keychain) or SSH (your keys in `~/.ssh`).

## Getting started

1. **Connect a repository.** On first launch a bar above the table asks you to connect one; it opens **Settings**.
   Under **GitHub repo**, press **Change…** and pick one of your repositories created by Claude Git Sync, paste an
   address (`owner/repo`, an HTTPS or SSH URL; GitLab and other servers work too) or let the app create a new private
   repository on GitHub. Public repositories are refused.
2. **Check** (⌘R). The app compares this Mac with the repository without changing anything and shows what the next
   sync would do.
3. **Sync Now** (⌘E). The first sync uploads your sessions; later syncs send only what changed.
4. **On your other Macs**, install the app and connect the same repository. Sessions that started elsewhere appear
   after the first sync.

<p align="center">
  <img src="docs/screenshots/en/first-run.png" alt="First launch: a bar above the table asks you to connect a repository" width="49%">
  <img src="docs/screenshots/en/repo.png" alt="Settings: your repositories created by Claude Git Sync and the repository address field" width="49%">
</p>

## Features

### Sessions table

Every session is a row and every Claude account on this Mac is a column with a checkbox. The green dot marks the
account Claude is signed in to right now.

- **All / Active / Archived / Deleted** with counts. Archived sessions carry a yellow box, deleted ones a red bin.
- Sub-sessions are indented under their parent and forks have a branch icon. Pinned sessions show a pin (gray when
  the pin comes from the parent).
- **Messages**, **Size** and **Last active** columns, plus an optional **Origin** column (the account a session
  started in). Click a header to sort; drag a divider to resize, double-click it to reset.
- Search by session title or folder.
- The footer shows how many sessions are listed, their total size and how many are in each account.
- Click a title to open the session details. ⌘-click or ⇧-click selects several rows; ⌘A selects every listed
  session.

### Choose which accounts list a session

<p align="center"><img src="docs/screenshots/en/apply.png" alt="Marked changes: green cells will be added, orange cells will be removed; Quit Claude and Apply" width="880"></p>

- Tick a box to add a session (with its sub-sessions) to that account; untick it to remove it. Changes are marked
  first (green: add, orange: remove) and applied together with **Apply** (⌘↩). A sync follows, so your other Macs
  match.
- Removing a session from an account never deletes the conversation. Its record is kept and comes back when you tick
  the box again, on any Mac.
- Claude keeps the records of the account it is signed in to in memory, so changes to that account need a restart:
  **Quit Claude & Apply** quits Claude, applies the changes and opens it again. Other accounts are updated while
  Claude runs.

### Check before you sync

<p align="center"><img src="docs/screenshots/en/check.png" alt="After Check: badges on each row and a summary in the status bar" width="880"></p>

- **Check** (⌘R) reads this Mac's sessions again and runs a dry run of the sync against the repository. It changes
  nothing.
- Each row gets a badge: *ahead* (will be pushed), *behind* (will be pulled), *push & pull*, *will fork*, *new folder*,
  *local only*, *remote only*, *open in Claude*, *running* or *won't pull*. Hover a badge for details such as "+12 messages · 4.2 MB to pull".
- The status bar sums it up, for example "5 sessions waiting to sync · 2 to push, 1.4 MB · 2 to pull, 7.3 MB · 1
  will fork".
- Sessions that started on another Mac and never came here are listed too; dashed checkboxes show which accounts
  they will appear in.
- Only sessions with new messages count as waiting. Claude's own bookkeeping lines go along with the next sync.

### Sync

<p align="center"><img src="docs/screenshots/en/syncing.png" alt="A sync in progress: phase, speed, sessions being pulled and pushed, progress bar and Stop" width="880"></p>

- **Sync Now** (⌘E) sends only new parts and downloads only missing ones. While it runs, the status bar shows the
  phase, the speed, the sessions being pulled and pushed, and a percentage.
- **Stop** halts right away. Everything pulled and pushed so far is kept, and the next sync continues where it
  stopped.
- Uploads go in batches of up to 256 MB and are retried automatically when the connection drops.
- A session that is open in Claude right now is left alone until it closes: new messages from this Mac still go
  out, incoming ones wait.

### Status bar and details

<p align="center"><img src="docs/screenshots/en/details.png" alt="The Details panel: status card, notices, accounts with Switch and Sign In, sessions changed in the last sync" width="880"></p>

- The bar at the bottom always shows where things stand: up to date, waiting to sync, syncing, stopped, or finished
  with issues.
- **Details** opens a panel with the full status (last sync, duration, pushed, pulled, the last Mac that pushed),
  notices, your accounts and the sessions changed in the last sync.
- **Switch** quits Claude and reopens it signed in to another account. **Sign In** opens Claude's sign-in page for
  an account whose sign-in isn't saved on this Mac.
- Notices tell you when a conversation was forked, when Claude needs a restart to show sessions that arrived
  (**Restart Claude**; the notice stays until Claude really restarts), or when open sessions will sync once closed.
- When another Mac has pushed changes that this Mac hasn't pulled, the bar says so:

<p align="center"><img src="docs/screenshots/en/github-ahead.png" alt="Status bar: new changes on GitHub" width="880"></p>

### Filter, sort and group

<p align="center">
  <img src="docs/screenshots/en/filter.png" alt="The Filter panel" width="49%">
  <img src="docs/screenshots/en/grouped.png" alt="Sessions grouped by folder with two filters applied" width="49%">
</p>

- **Filter** opens a single panel: **Show** (All / Out of sync / Partial), **Sort by** (last active, created, size,
  messages, name, folder, origin), **Order**, **Group by** (folder, origin account, origin Mac, last Mac, month),
  filters for origin account, origin Mac, last used on, last active, pin, archive and deletion, and **Columns**.
- Filters you pick show up as removable chips above the table.
- Groups show their session count, total size and how many sessions each account lists.

### Account column menu

<p align="center"><img src="docs/screenshots/en/account-menu.png" alt="The menu of an account's column header" width="880"></p>

Click an account's column header to add every listed session to that account, show only the sessions that are (or
aren't) in it, or highlight the column. To copy everything from one account to another, show the sessions in the
first account, then choose **Add all … listed sessions** in the second account's menu.

### Archive, move and delete

<p align="center">
  <img src="docs/screenshots/en/row-menu.png" alt="Right-click menu of a session" width="49%">
  <img src="docs/screenshots/en/deleted-menu.png" alt="Right-click menu of a deleted session: Delete from Disk and Delete Everywhere" width="49%">
</p>

- Right-click a row, or select several and right-click: **Show Details**, **Move to Active**, **Move to Archived**,
  **Move to Deleted**. Sub-sessions move with their parent, and moves are written when you press Apply.
- Archiving is written the way Claude writes it, in every account on this Mac, and reaches your other Macs with the
  next sync. The latest change wins, whichever account or Mac made it.
- A session is *deleted* once it is removed from every account. Deleted sessions offer two more actions, each with a
  confirmation:
  - **Delete from Disk…** removes the conversation files from all your Macs and keeps them in the repository. Adding
    the session to an account again brings them back.
  - **Delete Everywhere…** removes the files and records from all your Macs and from the latest state of the
    repository. Older commits still contain them, because the history is never rewritten. The confirmation warns you
    when no other session contains all of its messages.
- Files deleted on this Mac go to the macOS Trash.
- **Don't Sync** in the same menu keeps a session and its sub-sessions on this Mac: new messages are neither pushed nor
  pulled. **Don't Sync This Folder** does the same for a whole folder, including sessions you open there later and those from
  the terminal. What is already in the repository stays there; **Sync Again** picks up where it left off. The choice
  belongs to this Mac and isn't sent to the others.

<p align="center"><img src="docs/screenshots/en/delete-everywhere.png" alt="Delete Everywhere confirmation" width="880"></p>

### Session details

<p align="center"><img src="docs/screenshots/en/session-details.png" alt="Session details: general information, context usage, sub-sessions, transcripts, metadata and accounts" width="880"></p>

- **General:** folder, creation time and where the session started (account and Mac), last activity and the last Mac
  it was used on, size and messages, **context usage** (the tokens of the last reply against the model's context
  window, and how many times it was compacted), sync state, parent and sub-sessions (current and former), the
  session ID and its transcripts, with their sizes here and in the repository.
- **Metadata:** the title and who set it, previous titles, pin, archive, kind, pull requests and more.
- **Accounts:** for every account that has the session: status, model, effort, permission mode, last viewed, last
  active, messages, connectors and organization.

### Delete a rewound message everywhere

<p align="center">
  <img src="docs/screenshots/en/rewinds.png" alt="The Rewinds card in session details" width="49%">
  <img src="docs/screenshots/en/rewind-delete.png" alt="Confirmation for deleting a rewound message everywhere" width="49%">
</p>

When you rewind in Claude, the message you took back leaves the conversation but stays in the older transcript file,
and that file is synced like any other. If the message held something you didn't mean to keep, such as a password,
**Delete Everywhere…** in the **Rewinds** card removes it and the replies to it from this Mac, from the current state
of the repository and from your other Macs when they sync. Your current conversation doesn't change. Older commits and
Claude's own prompt history still have it, so change that password too.

### Settings

<p align="center"><img src="docs/screenshots/en/settings.png" alt="Settings: language, appearance, repository, accounts, Macs and troubleshooting" width="880"></p>

- **General:** language (English or Türkçe) and appearance (System, Light, Dark). **Sync by itself** (off at first) syncs
  shortly after a Claude session closes and after the Mac wakes up, as long as no change is waiting to be applied.
  **Update by itself** can be turned off. **Open at login** starts the app in the menu bar, without its window, when you
  log in to the Mac.
- **Repository:** the connected repository, with a lock when it is private. **Change…** lists your repositories
  created by Claude Git Sync and takes any address.
- **Accounts:** hide an account from the table, the filters and the menus. Nothing is deleted and it keeps syncing.
- **Macs:** the app version each Mac last synced with.
- **Troubleshooting:** logs (every step of each sync, kept for 14 days) and safety copies (files a sync replaced and
  snapshots of Claude's session records taken before they were changed). **Delete Old Copies…** shows how many copies
  are older than 30 days and deletes them once you confirm.

### Menu bar

<p align="center"><img src="docs/screenshots/en/menu-bar.png" alt="The menu bar window, opened from the Claude Git Sync icon in the macOS menu bar" width="760"></p>

The status, your accounts and any notices are one click away, with **Check** and **Sync Now**. The icon is filled
while syncing and shows an exclamation mark when something needs your attention.

### Dark mode

<p align="center"><img src="docs/screenshots/en/dark.png" alt="The main window in dark mode" width="880"></p>

### Keyboard shortcuts

| Keys | Action |
| --- | --- |
| ⌘R | Check |
| ⌘E | Sync Now |
| ⌘↩ | Apply marked changes |
| ⌘A | Select every listed session |
| Esc | Close a panel, cancel marked changes, or go back from a details page |

## How it works

### What is synced

- `~/.claude/projects/<project>/<session>.jsonl` and the session's folder (sub-agents, tool results).
- `~/.claude/file-history/<session>/` (the checkpoints Claude uses to restore files).
- Claude Desktop's session records:
  `~/Library/Application Support/Claude/claude-code-sessions/<account>/<organization>/local_*.json`.

Not synced: memory folders, Cowork sessions, Claude's settings, and symlinks that point to unrelated files. Sessions
that aren't in any account's list (for example ones started by scripts) are still synced; they just don't appear in
the table.

### Repository layout

Every file becomes a folder of numbered parts:

```
projects/_home-Projects-storefront/<session>.jsonl/000000-16777216-MacBook-Air
projects/_home-Projects-storefront/<session>.jsonl/000001-16777216-MacBook-Air
projects/_home-Projects-storefront/<session>.jsonl/000002-734003-Mac-mini
```

- A part's name is its sequence number, its size in bytes and the Mac that added it.
- Parts are never compressed or changed and stay under 16 MB (GitHub rejects files over 100 MB).
- `cat "<file>"/* > restored.jsonl` rebuilds any file.
- `_home` stands for each Mac's home folder, so different user names on different Macs work. Paths inside session
  records are stored as `${HOME}` and translated on every Mac.
- A session record is stored as the fields shared by every account and Mac (title, archive, parent, model, folder and
  so on) plus a per-Mac, per-account backup of the rest (`desktop/marks/…`).
- Pins, the pin order, origins (the account and Mac a session started on) and "removed from account" markers have
  their own small files.

### How a sync decides

| Situation | What happens |
| --- | --- |
| This Mac's file continues the repository's | Only the new part is pushed |
| The repository's file continues this Mac's | Only the missing parts are pulled and appended |
| Both sides have new messages | Fork: the newer conversation stays, the other becomes a separate session |
| Only Claude's internal lines differ | The side with messages wins; no fork |
| The session is running in Claude | Incoming changes wait; new messages from this Mac still go out |
| The file was deleted on this Mac | It isn't pulled back; it stays in the repository and on your other Macs |
| Two Macs changed different fields of a record | Both changes are kept |

### Safety

- Before anything is pushed, new messages and files are searched for access tokens of well-known services (GitHub, GitLab,
  Anthropic, OpenAI, Stripe, AWS, Slack, npm) and for private keys. A session that holds one stays on this Mac until you
  press **Push Anyway**; the other sessions sync as usual. This catches common formats, not every password.
- Public repositories are refused. On GitHub the app checks that the repository is private; on other servers it
  checks that the repository can't be read without signing in. For an SSH address it asks the same server over HTTPS;
  if the server doesn't answer there, the app can't tell, so make sure yourself that the repository is private.
- The repository is a backup: every sync adds a new commit, nothing is force-pushed and nothing is deleted from it on
  its own. The only exception is **Delete Everywhere…**, which you confirm, and it removes data only from the latest
  state, not from the history.
- Before it changes session records, the app takes a snapshot of them; files it replaces go to a trash folder. Both
  live in `~/.local/share/claude-git-sync/` and open from Settings. They are never deleted on their own, only when you
  ask for it in Settings.
- The app never writes Claude's settings file; it only reads it.
- If a session started on another Mac and its project folder doesn't exist here, the folder is created empty, so
  Claude opens the session instead of asking you to choose a folder.
- The app uses only the `main` branch and won't write to a repository that contains files it didn't create.

### Other Git servers

- Any HTTPS or SSH address works: `https://git.example.com/group/repo.git`, `git@git.example.com:group/repo.git`,
  `ssh://git@git.example.com:2222/group/repo.git`.
- Create an empty private repository on the server first; creating and listing repositories works only on GitHub.
- The server must support partial clone (`uploadpack.allowFilter`) and fetching objects by ID
  (`uploadpack.allowAnySHA1InWant` or Git protocol version 2). GitHub does. GitLab should, but it hasn't been tested
  against a real GitLab instance yet.

## Command line

The app has a command line mode for scripting and troubleshooting:

```bash
"/Applications/Claude Git Sync.app/Contents/MacOS/ClaudeGitSync" --cli status
```

| Command | What it does |
| --- | --- |
| `sync` | Sync with the connected repository |
| `status` | Show what would be pushed and pulled, without changing anything |
| `preview` | Show what the next sync would change in each session |
| `look` | Check whether the repository has changes this Mac hasn't pulled (exit code 0: same, 1: new changes, 2: couldn't check) |
| `last`, `log` | Summary of the last sync; the last lines of the log |
| `accounts`, `sessions` | Claude accounts on this Mac; sessions and the accounts that list them |
| `assign <session> <account> on\|off` | Add a session (with its sub-sessions) to an account's list, or remove it |
| `archive <session> on\|off`, `move active\|archived\|deleted <session>…` | Archive or move sessions |
| `purge <session> disk\|all` | Delete a session's files from your Macs, or everywhere |
| `rewinds <session>`, `cut <session> <rewind>` | List a session's rewinds; delete a rewound message everywhere |
| `repos`, `inspect <repo>`, `set-remote <repo>`, `create-repo <repo>` | List, inspect, connect or create repositories |
| `update [install]` | Look for a new release, download it and check its signature (`install`: also put it in place of the app) |

The command line speaks the language chosen in the app; put `CGS_LANG=en` or `CGS_LANG=tr` in front of a command to
change it for that command.

## Build from source

You need Xcode 26 or later (only its command line tools are used; there is no Xcode project).

```bash
git clone https://github.com/sefagurel/claude-git-sync.git
cd claude-git-sync
./build.sh
```

The app ends up in `build/Claude Git Sync.app`, built for both Apple silicon and Intel.

- `scripts/dev_build.sh` makes a quick debug build in `build/dev/`.
- `scripts/release.sh` builds the app and runs all test suites at once; `scripts/release.sh dmg` also creates a DMG.
- `scripts/notarize.sh` signs the app with a Developer ID certificate, has Apple notarize it and builds a signed DMG.
- **Switch** and **Sign In** use the account engine in `engine/`, a modified build of
  [cc-same](https://github.com/songkeys/cc-same) written in Rust. `scripts/build_engine.sh` builds it for both
  architectures into `build/engine/cc-same` (it needs [Rust](https://rustup.rs)), and `build.sh` bundles it from there,
  or from wherever `CC_SAME` points. Without it those two buttons report that the engine is missing; everything else
  works.

### Releases

Every merge into `main` is built and tested on GitHub (`.github/workflows/release.yml`), and so is every pull request.
After the maintainer approves the run, the app is signed with the Developer ID certificate, notarized by Apple and
published as a new release (`v0.1.1`, `v0.1.2`, …); the Homebrew cask is updated at the same time. The signing keys
live only in a protected `release` environment that runs on `main` and waits for that approval.
`scripts/setup_release_keys.sh` puts them there in one go: it exports the certificate from the keychain, waits for
the App Store Connect API key to be downloaded, creates a deploy key for the Homebrew tap and stores them all as
secrets of that environment. Installed apps pick up a new release on their own within a few minutes.

### Tests

- `python3 -I scripts/trials/two_macs.py <empty folder>`: four simulated Macs and a local repository, 393 checks.
- `python3 -I scripts/trials/edge_cases.py <empty folder>`: 60 edge cases running in parallel, 1,522 checks.
- `python3 -I scripts/trials/other_host.py <empty folder>`: non-GitHub servers over real HTTP Git, 67 checks.
- `scripts/trials/pencere/`: draws the window off-screen and takes screenshots; the pictures in this README come
  from it.

Set `CGS_BINARY` to the app binary to test a specific build (`scripts/release.sh` does this for you).

## Known limitations

- Claude Git Sync reads and writes files that Claude Desktop and Claude Code use internally. They are not a public
  API, so a Claude update may change them. Your repository keeps every version, but use the app with that in mind.
- The app works with one repository at a time.
- Writing to the account Claude is signed in to, and switching accounts, need Claude to quit and reopen; the app
  does this for you when you ask.
- Other Git servers haven't been tested with a real GitLab instance yet.

## Credits

Account switching uses [cc-same](https://github.com/songkeys/cc-same) by Songkeys, released under the MIT License.
The app bundles a modified build of it; its source is in `engine/` (`engine/UPSTREAM.md` lists the changes) and its
license is included in the app.

## License

Claude Git Sync is released under the [MIT License](LICENSE).
