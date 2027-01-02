import Foundation

enum Lead {
    case remote
    case local
    case both
}

struct RecordProgress {
    var current: String?
    var prior: [String]
    var leftAt: [String: Any]
    var lastActivity: Int64?
    var turns: Int64?
    var title: String?

    init(_ object: [String: Any]) {
        current = object["cliSessionId"] as? String
        prior = (((object["priorCliSessionIds"] as? [Any]) ?? []) + ((object["overflowCliSessionIds"] as? [Any]) ?? [])).compactMap { $0 as? String }
        leftAt = object["priorCliSessionLeftAt"] as? [String: Any] ?? [:]
        lastActivity = (object["lastActivityAt"] as? NSNumber)?.int64Value
        turns = (object["completedTurns"] as? NSNumber)?.int64Value
        title = object["title"] as? String
    }

    func left(_ transcript: String) -> Int64? {
        (leftAt[transcript] as? NSNumber)?.int64Value ?? lastActivity
    }

    func sameConversation(as other: RecordProgress) -> Bool {
        current != nil && current == other.current && lastActivity != nil && lastActivity == other.lastActivity
            && turns == other.turns && title == other.title
    }
}

enum RecordRules {
    static let placeholder = "${HOME}"
    static let limit = 10 * 1024 * 1024
    static let stateKeys = ["isArchived", "archiveSetAtMs", "autoArchiveExempt", "archivedInTerminalAtMs"]
    static let conversationKeys = ["cliSessionId", "priorCliSessionIds", "priorCliSessionLeftAt", "overflowCliSessionIds", "unarchivedCliSessionId",
                                   "historyOnlyCliSessionId", "lastActivityAt", "completedTurns"]
    static let lineageKeys = ["lineageDetached", "lineageDetachedBy", "displayParentSessionId", "spawnedFrom"]
    static let titleKeys = ["title", "titleSource", "titleSetAtMs", "previousTitles"]
    static let accountKeys: Set<String> = [
        "remoteMcpServersConfig", "enabledMcpTools", "withheldConnectorHosts", "bridgeSessionIds", "bridgeSessionId",
        "steeredByRemoteClient", "publishedArtifacts", "isStarred", "pinCopyId", "sshRemoteProcessId", "sshReattach",
        "promptAppendSnapshot", "toolSurfaceSnapshot",
    ]

    static func isAccountBound(_ key: String) -> Bool {
        accountKeys.contains(key) || key.hasPrefix("remoteControl")
    }

    static func mapStrings(_ value: Any, _ transform: (String) -> String) -> Any {
        if let text = value as? String { return transform(text) }
        if let list = value as? [Any] { return list.map { mapStrings($0, transform) } }
        if let object = value as? [String: Any] { return object.mapValues { mapStrings($0, transform) } }
        return value
    }

    static func swapPrefix(_ object: [String: Any], from: String, to: String) -> [String: Any] {
        let swapped = mapStrings(object) { text in
            if text == from { return to }
            if text.hasPrefix(from + "/") { return to + text.dropFirst(from.count) }
            return text
        }
        return swapped as? [String: Any] ?? object
    }

    static func portable(_ object: [String: Any], home: String) -> [String: Any] {
        swapPrefix(object.filter { !isAccountBound($0.key) }, from: home, to: placeholder)
    }

    static func localized(_ object: [String: Any], home: String) -> [String: Any] {
        swapPrefix(object.filter { !isAccountBound($0.key) }, from: placeholder, to: home)
    }

    static func needsRestart(_ old: [String: Any], _ new: [String: Any]) -> Bool {
        sharedKeys.flatMap { $0 }.contains { !["lastActivityAt", "completedTurns"].contains($0) && !same(old[$0], new[$0]) }
    }

    static func isPinned(_ object: [String: Any]) -> Bool {
        object["isStarred"] as? Bool == true
    }

    static func merged(incoming: [String: Any], existing: [String: Any]) -> [String: Any] {
        var result = incoming
        for (key, value) in existing where isAccountBound(key) {
            result[key] = value
        }
        for key in stateKeys {
            result[key] = existing[key]
        }
        return result
    }

    static func encode(_ object: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    static func decode(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func further(remote: RecordProgress, local: RecordProgress) -> Lead? {
        if let theirs = remote.current, let mine = local.current, theirs != mine {
            let keptOn = { (moved: RecordProgress, stayed: RecordProgress, transcript: String) -> Bool in
                guard let last = stayed.lastActivity, let left = moved.left(transcript) else { return false }
                return last > left + 1000
            }
            if remote.prior.contains(mine) {
                return keptOn(remote, local, mine) ? .both : .remote
            }
            if local.prior.contains(theirs) {
                return keptOn(local, remote, theirs) ? .both : .local
            }
            return .both
        }
        if let theirs = remote.lastActivity, let mine = local.lastActivity, theirs != mine {
            return theirs > mine ? .remote : .local
        }
        if let theirs = remote.turns, let mine = local.turns, theirs != mine {
            return theirs > mine ? .remote : .local
        }
        return nil
    }

    static func same(_ first: Any?, _ second: Any?) -> Bool {
        switch (first, second) {
        case (nil, nil): return true
        case (let one?, let two?): return (one as AnyObject).isEqual(two)
        default: return false
        }
    }

    static let sharedKeys: [[String]] = [conversationKeys, lineageKeys, titleKeys, stateKeys]

    static func values(_ object: [String: Any], _ keys: [String]) -> [Any?] {
        keys.map { object[$0] }
    }

    static func canonical(_ values: [Any?]) -> String {
        let wrapped: [Any] = values.map { $0 ?? NSNull() }
        guard let data = try? JSONSerialization.data(withJSONObject: wrapped, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func titleTime(_ object: [String: Any]) -> Int64 {
        (object["titleSetAtMs"] as? NSNumber)?.int64Value ?? 0
    }

    static func titleRank(_ object: [String: Any]) -> Int {
        guard object["title"] != nil else { return 0 }
        return object["titleSource"] as? String == "auto" ? 1 : 2
    }

    static func focus(_ object: [String: Any]) -> Int64 {
        (object["lastFocusedAt"] as? NSNumber)?.int64Value ?? 0
    }

    static func timed(_ group: Int, _ first: [String: Any], _ second: [String: Any]) -> Bool? {
        switch group {
        case 2:
            let (a, b) = (titleTime(first), titleTime(second))
            return a == b ? nil : a > b
        case 3:
            let (a, b) = (archiveTime(first), archiveTime(second))
            return a == b ? nil : a > b
        default:
            return nil
        }
    }

    static func digest(_ object: [String: Any], _ group: Int) -> String {
        GitHash.blob(Data(canonical(values(object, sharedKeys[group])).utf8))
    }

    static func settle(_ group: Int, _ first: [String: Any], _ second: [String: Any]) -> Bool {
        if group == 1, (first["lineageDetached"] as? Bool == true) != (second["lineageDetached"] as? Bool == true) {
            return first["lineageDetached"] as? Bool == true
        }
        if group == 2, titleRank(first) != titleRank(second) { return titleRank(first) > titleRank(second) }
        if group == 3, isArchived(first) != isArchived(second) { return isArchived(first) }
        let (a, b) = (focus(first), focus(second))
        if a != b { return a > b }
        return canonical(values(first, sharedKeys[group])) >= canonical(values(second, sharedKeys[group]))
    }

    static func compose(mine: [String: Any], theirs: [String: Any], base: [String: Any]?, lead: Lead?) -> [String: Any] {
        var result = base.map { blend(base: $0, mine: mine, theirs: theirs, preferMine: lead == .local) } ?? (lead == .local ? mine : theirs)
        for (group, keys) in sharedKeys.enumerated() {
            let (here, there) = (values(mine, keys), values(theirs, keys))
            if sameAll(here, there) { continue }
            let takeMine: Bool
            if group == 0, let lead, lead != .both {
                takeMine = lead == .local
            } else if let base, !sameAll(here, values(base, keys)) != !sameAll(there, values(base, keys)) {
                takeMine = !sameAll(here, values(base, keys))
            } else if let timed = timed(group, mine, theirs) {
                takeMine = timed
            } else {
                takeMine = settle(group, mine, theirs)
            }
            for key in keys {
                if let value = takeMine ? mine[key] : theirs[key] { result[key] = value } else { result.removeValue(forKey: key) }
            }
        }
        return result
    }

    static func sameAll(_ first: [Any?], _ second: [Any?]) -> Bool {
        first.count == second.count && zip(first, second).allSatisfy { same($0, $1) }
    }

    static func blend(base: [String: Any], mine: [String: Any], theirs: [String: Any], preferMine: Bool) -> [String: Any] {
        var result: [String: Any] = [:]
        for key in Set(base.keys).union(mine.keys).union(theirs.keys) {
            let (old, here, there) = (base[key], mine[key], theirs[key])
            let chosen = same(here, old) ? there : same(there, old) ? here : (preferMine ? here : there)
            if let chosen { result[key] = chosen }
        }
        return result
    }

    static func isArchived(_ object: [String: Any]) -> Bool {
        object["isArchived"] as? Bool == true
    }

    static func archiveTime(_ object: [String: Any]) -> Int64 {
        max((object["archiveSetAtMs"] as? NSNumber)?.int64Value ?? 0, (object["archivedInTerminalAtMs"] as? NSNumber)?.int64Value ?? 0)
    }

    static func transcripts(_ object: [String: Any]) -> [String] {
        var ids = ["cliSessionId", "unarchivedCliSessionId", "historyOnlyCliSessionId"].compactMap { object[$0] as? String }
        for key in ["priorCliSessionIds", "overflowCliSessionIds"] {
            ids += (object[key] as? [Any])?.compactMap { $0 as? String } ?? []
        }
        return ids
    }

    static func origin(_ object: [String: Any]) -> (session: String, fork: Bool)? {
        if let shown = object["displayParentSessionId"] as? String { return (shown, false) }
        guard object["lineageDetached"] as? Bool != true, let spawned = object["spawnedFrom"] as? [String: Any],
              let session = spawned["sessionId"] as? String else { return nil }
        return (session, spawned["userFork"] as? Bool == true)
    }

    static func forkSource(_ object: [String: Any]) -> String? {
        object["lineageDetached"] as? Bool == true ? nil : object["forkedFromSessionId"] as? String
    }

    static func archiveIndex(_ sessions: [String]) -> Data {
        let names = sessions.sorted().map { "\"\($0)\"" }.joined(separator: ",")
        return Data("{\"v\":1,\"archived\":[\(names)]}".utf8)
    }
}

struct LocalRecord {
    var path: String
    var url: URL
    var mtime: Int64
    var object: [String: Any]
    var portable: Data
    var oid: String
}

struct RecordPrep {
    var contents: [String: Data] = [:]
    var bases: [String: Data] = [:]
    var owners: [String: Set<String>] = [:]
    var conversations: [String: String] = [:]
}

struct RecordContext {
    var remoteTranscripts: Set<String> = []
    var claudeRunning: Bool
    var openAccount: String?
    var blocked: Set<String>
    var localAhead: Set<String>
    var remoteAhead: Set<String>
    var host = ""

    func holds(_ account: String) -> Bool {
        claudeRunning && (openAccount == nil || openAccount == account)
    }
}

struct RecordSync {
    static let markerPrefix = "removed_"

    let paths: AppPaths
    let layout: Layout

    static func settled(_ transcript: String, here: Set<String>, remote: Set<String>) -> Bool {
        here.contains(transcript) || !remote.contains(transcript)
    }

    static func identity(_ path: String) -> (account: String, organization: String, session: String)? {
        let pieces = path.split(separator: "/", omittingEmptySubsequences: false)
        guard pieces.count == 4, pieces[0] == Layout.recordsRoot, Layout.isSessionID(pieces[1]), Layout.isSessionID(pieces[2]),
              pieces[3].hasPrefix("local_"), pieces[3].hasSuffix(".json") else { return nil }
        let session = pieces[3].dropFirst(6).dropLast(5)
        guard Layout.isSessionID(session) else { return nil }
        return (String(pieces[1]), String(pieces[2]), String(session))
    }

    static func marker(_ path: String) -> String? {
        guard let identity = identity(path) else { return nil }
        return "\(Layout.recordsRoot)/\(identity.account)/\(identity.organization)/\(markerPrefix)\(identity.session).json"
    }

    static func marked(_ path: String) -> String? {
        let pieces = path.split(separator: "/", omittingEmptySubsequences: false)
        guard pieces.count == 4, pieces[0] == Layout.recordsRoot, pieces[3].hasPrefix(markerPrefix), pieces[3].hasSuffix(".json") else { return nil }
        let record = "\(pieces[0])/\(pieces[1])/\(pieces[2])/local_\(pieces[3].dropFirst(markerPrefix.count))"
        return identity(record) == nil ? nil : record
    }

    func folder(_ path: String) -> URL? {
        guard let identity = RecordSync.identity(path) else { return nil }
        return paths.records.appendingPathComponent(identity.account, isDirectory: true)
            .appendingPathComponent(identity.organization, isDirectory: true)
    }

    func parkedURL(_ path: String) -> URL? {
        guard let identity = RecordSync.identity(path) else { return nil }
        return paths.parked.appendingPathComponent(identity.account, isDirectory: true)
            .appendingPathComponent(identity.organization, isDirectory: true)
            .appendingPathComponent("local_\(identity.session).json")
    }

    func load() -> [String: LocalRecord] {
        load(from: paths.records)
    }

    func loadParked() -> [String: LocalRecord] {
        load(from: paths.parked)
    }

    private func load(from root: URL) -> [String: LocalRecord] {
        var records: [String: LocalRecord] = [:]
        for account in FileOps.names(in: root) where Layout.isSessionID(account[...]) {
            let accountFolder = root.appendingPathComponent(account, isDirectory: true)
            guard FileOps.info(accountFolder.path)?.isDirectory == true else { continue }
            for organization in FileOps.names(in: accountFolder) where Layout.isSessionID(organization[...]) {
                let folder = accountFolder.appendingPathComponent(organization, isDirectory: true)
                guard FileOps.info(folder.path)?.isDirectory == true else { continue }
                for name in FileOps.names(in: folder) where name.hasPrefix("local_") && name.hasSuffix(".json") {
                    let path = "\(Layout.recordsRoot)/\(account)/\(organization)/\(name)"
                    records[path] = read(folder.appendingPathComponent(name), path: path)
                }
            }
        }
        return records
    }

    func read(_ url: URL, path: String) -> LocalRecord? {
        let name = url.lastPathComponent
        guard RecordSync.identity(path) != nil, let info = FileOps.info(url.path), info.isRegular, info.size <= RecordRules.limit,
              let data = try? Data(contentsOf: url), let object = RecordRules.decode(data),
              object["sessionId"] as? String == String(name.dropLast(5)),
              (object["prewarmHidden"] as? Bool) != true,
              let portable = RecordRules.encode(RecordRules.portable(object, home: paths.home)) else { return nil }
        return LocalRecord(path: path, url: url, mtime: info.mtime, object: object, portable: portable, oid: GitHash.blob(portable))
    }

    func titles() -> [String: String] {
        var titles: [String: String] = [:]
        for record in load().values {
            guard let title = record.object["title"] as? String, !title.isEmpty else { continue }
            let progress = RecordProgress(record.object)
            for transcript in [progress.current].compactMap({ $0 }) + progress.prior {
                titles[transcript] = title
            }
        }
        return titles
    }

    func fetchContents(_ wanted: [String: [Part]], _ git: GitStore) throws -> [String: Data] {
        guard !wanted.isEmpty else { return [:] }
        try git.fetch(Array(Set(wanted.values.flatMap { $0.map(\.oid) })))
        let order = wanted.keys.sorted().flatMap { path in (wanted[path] ?? []).map { (path, $0.oid) } }
        var contents: [String: Data] = [:]
        var missing = Set<String>()
        var cursor = 0
        try git.read(order.map(\.1)) { _, content in
            let path = order[cursor].0
            cursor += 1
            if let content {
                contents[path, default: Data()].append(content)
            } else {
                missing.insert(path)
            }
        }
        git.clearScratch()
        missing.forEach { contents[$0] = nil }
        return contents
    }

    private func deletionTime(_ folder: URL, _ session: String, _ object: [String: Any]) -> Int64? {
        let times = ([session] + RecordRules.transcripts(object)).compactMap { id -> Int64? in
            guard let text = try? String(contentsOf: folder.appendingPathComponent("deleted_\(id)"), encoding: .utf8) else { return nil }
            return Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
        return times.max()
    }

    private func hasDeletionMark(_ folder: URL, _ session: String, _ object: [String: Any]) -> Bool {
        deletionTime(folder, session, object) != nil
    }

    func isDeleted(_ record: LocalRecord, in folder: URL) -> Bool {
        RecordSync.identity(record.path).map { hasDeletionMark(folder, $0.session, record.object) } ?? false
    }

    func standing(remote: RemoteTree, index: LocalIndex, contents: [String: Data]) -> (revived: Set<String>, dormant: Set<String>) {
        let local = load()
        let parked = loadParked()
        var revived = Set<String>()
        var active = Set<String>()
        var listed = Set<String>()
        for path in index.files.keys.compactMap(RecordSync.marked) {
            guard let markerPath = RecordSync.marker(path) else { continue }
            let isMarked = remote[markerPath] != nil
            if let record = local[path] {
                if isMarked { revived.formUnion(RecordRules.transcripts(record.object)) }
            } else if let record = parked[path], !isMarked {
                revived.formUnion(RecordRules.transcripts(record.object))
            }
        }
        for (path, record) in local {
            let ids = RecordRules.transcripts(record.object)
            listed.formUnion(ids)
            active.formUnion(ids)
            if index.files[path] == nil { revived.formUnion(ids) }
        }
        for (path, record) in parked where local[path] == nil {
            listed.formUnion(RecordRules.transcripts(record.object))
        }
        for (path, data) in contents where local[path] == nil && parked[path] == nil {
            guard let identity = RecordSync.identity(path), let folder = folder(path), let markerPath = RecordSync.marker(path),
                  let object = RecordRules.decode(data) else { continue }
            let ids = RecordRules.transcripts(object)
            listed.formUnion(ids)
            guard remote[markerPath] == nil, index.files[path]?.gone != true, deletionTime(folder, identity.session, object) == nil else { continue }
            active.formUnion(ids)
            if index.files[path] == nil { revived.formUnion(ids) }
        }
        active.formUnion(revived)
        return (revived, listed.subtracting(active))
    }

    func transcriptURL(_ id: String) -> URL? {
        for key in FileOps.names(in: paths.projects) {
            let url = paths.projects.appendingPathComponent(key, isDirectory: true).appendingPathComponent("\(id).jsonl")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    func write(_ object: [String: Any], to url: URL, replacing expected: Int64?) throws {
        guard let data = RecordRules.encode(object), data.count <= RecordRules.limit else {
            throw Failure(say("\(url.lastPathComponent) couldn't be encoded for writing", "\(url.lastPathComponent) yazılacak biçime çevrilemedi"))
        }
        try FileOps.ensureDirectory(url.deletingLastPathComponent())
        let temporary = url.deletingLastPathComponent().appendingPathComponent("\(Layout.tempPrefix)\(getpid())-\(url.lastPathComponent)")
        try? FileManager.default.removeItem(at: temporary)
        try FileOps.writePrivate(data, to: temporary)
        if let expected {
            guard FileOps.info(url.path)?.mtime == expected else {
                try? FileManager.default.removeItem(at: temporary)
                throw Failure(say("\(url.lastPathComponent) changed during the sync", "\(url.lastPathComponent) eşitleme sırasında değişti"))
            }
            try FileOps.moveOver(temporary, to: url)
        } else if !FileOps.moveExclusive(temporary, to: url) {
            try? FileManager.default.removeItem(at: temporary)
            throw Failure(say("\(url.lastPathComponent) already exists", "\(url.lastPathComponent) zaten var"))
        }
    }

    private func marks(_ record: LocalRecord) -> [String] {
        guard let identity = RecordSync.identity(record.path) else { return [] }
        var ids = [identity.session]
        for id in RecordRules.transcripts(record.object) where !ids.contains(id) {
            ids.append(id)
        }
        return ids
    }

    func clearMarks(_ folder: URL, _ ids: [String]) {
        let trash = paths.trash.appendingPathComponent(FileOps.stamp(), isDirectory: true)
        let place = "\(Layout.recordsRoot)/\(folder.deletingLastPathComponent().lastPathComponent)/\(folder.lastPathComponent)"
        for id in ids {
            let mark = folder.appendingPathComponent("deleted_\(id)")
            guard FileManager.default.fileExists(atPath: mark.path) else { continue }
            try? FileOps.moveAside(mark, into: trash, relative: "\(place)/deleted_\(id)")
        }
    }

    func park(_ record: LocalRecord) throws {
        guard let target = parkedURL(record.path) else {
            throw Failure(say("\(record.url.lastPathComponent) couldn't be removed from the list", "\(record.url.lastPathComponent) listeden çıkarılamadı"))
        }
        try FileOps.ensureDirectory(target.deletingLastPathComponent())
        try FileOps.moveOver(record.url, to: target)
        let folder = record.url.deletingLastPathComponent()
        let now = Data(String(Int64(Date().timeIntervalSince1970 * 1000)).utf8)
        for id in marks(record) {
            let mark = folder.appendingPathComponent("deleted_\(id)")
            if !FileManager.default.fileExists(atPath: mark.path) {
                try? FileOps.writePrivate(now, to: mark)
            }
        }
    }

    func unpark(_ record: LocalRecord) throws {
        guard let folder = folder(record.path) else {
            throw Failure(say("\(record.url.lastPathComponent) couldn't be restored", "\(record.url.lastPathComponent) geri getirilemedi"))
        }
        try FileOps.ensureDirectory(folder)
        let target = folder.appendingPathComponent(record.url.lastPathComponent)
        guard FileOps.moveExclusive(record.url, to: target) else {
            throw Failure(say("\(target.lastPathComponent) is already in the list", "\(target.lastPathComponent) zaten listede"))
        }
        clearMarks(folder, marks(record))
    }

    func refreshArchiveIndex(_ folder: URL) {
        var archived: [String] = []
        for name in FileOps.names(in: folder) where name.hasPrefix("local_") && name.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)), let object = RecordRules.decode(data),
                  RecordRules.isArchived(object) else { continue }
            archived.append(String(name.dropLast(5)))
        }
        let url = folder.appendingPathComponent("archived-sessions.idx")
        let payload = RecordRules.archiveIndex(archived)
        if (try? Data(contentsOf: url)) != payload {
            try? payload.write(to: url, options: .atomic)
        }
    }

    func snapshot(_ stamp: String) {
        let target = paths.snapshots.appendingPathComponent(stamp, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: target.path), FileManager.default.fileExists(atPath: paths.records.path) else { return }
        try? FileOps.ensureDirectory(target)
        try? FileOps.clone(paths.records, to: target.appendingPathComponent("claude-code-sessions", isDirectory: true))
    }

    func prepare(remote: RemoteTree, git: GitStore, index: LocalIndex) throws -> RecordPrep {
        let local = load()
        let parked = loadParked()
        var wanted: [String: [Part]] = [:]
        var earlier: [String: [Part]] = [:]
        var removed = Set<String>()
        for (path, parts) in remote where RecordSync.identity(path) != nil {
            let isMarked = RecordSync.marker(path).map { remote[$0] != nil } ?? false
            let differs = { (record: LocalRecord) in !(parts.count == 1 && parts[0].oid == record.oid) }
            if let record = local[path] {
                if differs(record) { wanted[path] = parts }
            } else if let record = parked[path] {
                if !isMarked && differs(record) { wanted[path] = parts }
            } else if index.files[path] == nil || isMarked || index.files[path]?.gone == false {
                wanted[path] = parts
            }
            if isMarked { removed.insert(path) }
        }
        for (path, record) in local {
            guard let base = index.files[path], !base.gone, base.parts.count == 1, let token = base.parts.first,
                  let oid = token.split(separator: ":").last.map(String.init), oid != record.oid else { continue }
            earlier[path] = [Part(name: "", length: Part.tokenLength(token), oid: oid)]
        }
        var prep = RecordPrep(contents: try fetchContents(wanted, git))
        prep.bases = (try? fetchContents(earlier, git)) ?? [:]
        let note = { (path: String, object: [String: Any]) in
            guard let account = RecordSync.identity(path)?.account else { return }
            let ids = RecordRules.transcripts(object)
            for transcript in ids {
                prep.owners[transcript, default: []].insert(account)
                if prep.conversations[transcript] == nil, let first = ids.first { prep.conversations[transcript] = first }
            }
        }
        local.values.forEach { note($0.path, $0.object) }
        for (path, data) in prep.contents where !removed.contains(path) {
            if let object = RecordRules.decode(data) { note(path, object) }
        }
        return prep
    }

    func run(remote: RemoteTree, prep: RecordPrep, index: inout LocalIndex, report: inout SyncReport, context: RecordContext,
             skip: Set<String> = []) throws -> [Upload] {
        let transcripts = Scanner(paths: paths, layout: layout).transcripts()
        let settled = { (transcript: String) -> Bool in RecordSync.settled(transcript, here: transcripts, remote: context.remoteTranscripts) }
        let skipped = { (object: [String: Any]) -> Bool in (object["sessionId"] as? String).map(skip.contains) ?? false }
        let contents = skip.isEmpty ? prep.contents : prep.contents.filter { item in
            RecordSync.identity(item.key).map { !skip.contains("local_" + $0.session) } ?? true
        }
        var uploads: [Upload] = []
        var touched = Set<URL>()
        var held = Set<String>()
        var moved = false
        var appeared = false
        let stamp = FileOps.stamp()
        var local = load().filter { !skipped($0.value.object) }
        var parked = loadParked().filter { !skipped($0.value.object) }
        var refreshed: [String: Set<Int>] = [:]
        var deferred = Set<String>()
        var notes: [ForkNote] = []
        func fork(_ source: [String: Any], original: String, loser: String, winner: [String: Any], folder: URL, account: String,
                  organization: String, host: String, keptLocal: Bool) throws -> ForkNote? {
            let id = Forker.identifier("record-fork:\(original):\(loser)")
            let forkPath = "\(Layout.recordsRoot)/\(account)/\(organization)/local_\(id).json"
            let title = (source["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? String(loser.prefix(8))
            var name = say("\(title) (\(host) fork)", "\(title) (\(host) çatalı)")
            if let data = contents[forkPath], let known = RecordRules.decode(data)?["title"] as? String {
                name = known
            } else if let known = local[forkPath]?.object["title"] as? String {
                name = known
            }
            if local[forkPath] == nil && remote[forkPath] == nil {
                guard let from = transcriptURL(loser) else { return nil }
                let others = RecordRules.transcripts(winner).filter { $0 != loser }.compactMap(transcriptURL)
                if !others.isEmpty, let own = try? Talk.keys(from) {
                    let rest = others.reduce(Set<String>()) { $0.union((try? Talk.keys($1)) ?? []) }
                    if own.isSubset(of: rest) {
                        Log.write(say("no fork created: \(loser) · all of its messages are in the main session", "çatal açılmadı: \(loser) · bütün mesajları asıl oturumda var"))
                        return nil
                    }
                }
                var transcript = loser
                if RecordRules.transcripts(winner).contains(loser) {
                    transcript = Forker.identifier("record-fork-transcript:\(original):\(loser)")
                    let project = from.deletingLastPathComponent()
                    let target = project.appendingPathComponent("\(transcript).jsonl")
                    if !FileManager.default.fileExists(atPath: target.path) { try FileOps.clone(from, to: target) }
                    let forker = Forker(paths: paths, layout: layout)
                    forker.cloneOnce(project.appendingPathComponent(loser, isDirectory: true), to: project.appendingPathComponent(transcript, isDirectory: true))
                    forker.cloneOnce(paths.fileHistory.appendingPathComponent(loser, isDirectory: true), to: paths.fileHistory.appendingPathComponent(transcript, isDirectory: true))
                }
                var copy = source.filter { !Forker.dropped.contains($0.key) && !$0.key.hasPrefix("remoteControl") }
                copy["sessionId"] = "local_\(id)"
                copy["cliSessionId"] = transcript
                copy["title"] = name
                copy["titleSource"] = "user"
                copy["titleSetAtMs"] = Int64(Date().timeIntervalSince1970 * 1000)
                copy["forkedFromSessionId"] = "local_\(original)"
                let file = folder.appendingPathComponent("local_\(id).json")
                try write(copy, to: file, replacing: nil)
                if let written = read(file, path: forkPath) {
                    local[forkPath] = written
                    send(forkPath, written.portable, RecordRules.isArchived(written.object))
                }
                report.recordsForked += 1
                if context.holds(account) {
                    appeared = true
                    report.recordsAppeared += 1
                }
            }
            return ForkNote(session: loser, fork: id, name: name, keptLocal: keptLocal)
        }
        let changedGroups = { (old: [String: Any], new: [String: Any]) -> Set<Int> in
            Set(RecordRules.sharedKeys.indices.filter { group in
                let keys = RecordRules.sharedKeys[group]
                return !RecordRules.sameAll(keys.map { old[$0] }, keys.map { new[$0] })
            })
        }
        for path in remote.keys.sorted() where local[path] == nil && parked[path] == nil && index.files[path]?.gone != true {
            guard let identity = RecordSync.identity(path), let folder = folder(path), let markerPath = RecordSync.marker(path),
                  remote[markerPath] == nil, index.files[markerPath] == nil,
                  let data = contents[path], let incoming = RecordRules.decode(data),
                  let deleted = deletionTime(folder, identity.session, incoming), let target = parkedURL(path) else { continue }
            if index.files[path] == nil, deleted < RecordProgress(incoming).lastActivity ?? 0 { continue }
            try? write(RecordRules.localized(incoming, home: paths.home), to: target, replacing: nil)
            if let record = read(target, path: path) {
                parked[path] = record
                report.recordsDeletedHere += 1
            }
        }
        let entry = { (parts: [Part], archived: Bool?) in
            IndexEntry(size: 0, mtime: 0, parts: parts.tokens, gone: false, archived: archived)
        }
        let send = { (path: String, data: Data, archived: Bool) in
            let old = (remote[path] ?? []).map(\.name)
            uploads.removeAll { $0.path == path }
            uploads.append(Upload(path: path, file: nil, data: data, offset: 0, end: Int64(data.count), removes: old, size: 0, mtime: 0, archived: archived))
        }
        let marked = remote.keys.compactMap(RecordSync.marked)
        let acknowledged = index.files.keys.compactMap(RecordSync.marked)
        for path in Set(parked.keys).union(marked).union(acknowledged).sorted() {
            guard let identity = RecordSync.identity(path), let folder = folder(path), let markerPath = RecordSync.marker(path) else { continue }
            let mark = remote[markerPath]
            let based = index.files[markerPath] != nil
            let active = local[path]
            let away = active == nil ? parked[path] : nil
            if let away, let mark {
                held.insert(path)
                index.files[markerPath] = entry(mark, nil)
                if remote[path] == nil { send(path, away.portable, RecordRules.isArchived(away.object)) }
            } else if let away, based {
                held.insert(path)
                let transcript = away.object["cliSessionId"] as? String ?? ""
                guard settled(transcript), !context.blocked.contains(transcript) else {
                    report.recordsPending += 1
                    continue
                }
                snapshot(stamp)
                do {
                    try unpark(away)
                    index.files[markerPath] = nil
                    held.remove(path)
                    moved = true
                    report.recordsRestored += 1
                    report.accounts[identity.account, default: AccountActivity()].added += 1
                    touched.insert(folder)
                    if context.holds(identity.account) {
                        appeared = true
                        report.recordsAppeared += 1
                    }
                } catch {
                    report.problems.append("\(path): \(error.localizedDescription)")
                }
            } else if let away {
                held.insert(path)
                let note = Data("{\"removedAt\":\(Int64(Date().timeIntervalSince1970 * 1000))}".utf8)
                uploads.append(Upload(path: markerPath, file: nil, data: note, offset: 0, end: Int64(note.count), size: 0, mtime: 0))
                if remote[path] == nil { send(path, away.portable, RecordRules.isArchived(away.object)) }
            } else if let mark, active != nil, based {
                uploads.append(Upload(path: markerPath, file: nil, data: nil, offset: 0, end: 0, removes: mark.map(\.name), size: 0, mtime: 0))
            } else if let mark, let active {
                held.insert(path)
                if context.holds(identity.account) {
                    report.removalsWaiting += 1
                    continue
                }
                snapshot(stamp)
                do {
                    try park(active)
                    index.files[markerPath] = entry(mark, nil)
                    moved = true
                    report.recordsRemoved += 1
                    report.accounts[identity.account, default: AccountActivity()].removed += 1
                    touched.insert(folder)
                } catch {
                    report.problems.append("\(path): \(error.localizedDescription)")
                }
            } else if let mark {
                held.insert(path)
                index.files[markerPath] = entry(mark, nil)
                if let data = contents[path], let incoming = RecordRules.decode(data), let target = parkedURL(path) {
                    try? write(RecordRules.localized(incoming, home: paths.home), to: target, replacing: nil)
                }
            } else if based {
                index.files[markerPath] = nil
            }
        }
        if moved { local = load().filter { !skipped($0.value.object) } }
        let known = index.files.keys.filter { layout.isRecord($0) }
        for path in Set(local.keys).union(remote.keys.filter { RecordSync.identity($0) != nil }).union(known).sorted() where !held.contains(path) {
            guard let identity = RecordSync.identity(path), let folder = folder(path) else { continue }
            let base = index.files[path]
            switch (local[path], remote[path]) {
            case (nil, nil):
                index.files[path] = nil
            case (let record?, nil):
                send(path, record.portable, RecordRules.isArchived(record.object))
            case (nil, let parts?):
                if base != nil {
                    index.files[path]?.gone = true
                    continue
                }
                guard let data = contents[path], let incoming = RecordRules.decode(data) else {
                    report.problems.append(say("\(path): the remote record couldn't be read", "\(path): uzaktaki kayıt okunamadı"))
                    continue
                }
                if hasDeletionMark(folder, identity.session, incoming) {
                    report.recordsDeletedHere += 1
                    index.files[path] = IndexEntry(size: 0, mtime: 0, parts: parts.tokens, gone: true)
                    continue
                }
                let transcript = incoming["cliSessionId"] as? String ?? ""
                guard settled(transcript), !context.blocked.contains(transcript) else {
                    report.recordsPending += 1
                    continue
                }
                snapshot(stamp)
                do {
                    try write(RecordRules.localized(incoming, home: paths.home), to: folder.appendingPathComponent("local_\(identity.session).json"), replacing: nil)
                    index.files[path] = entry(parts, RecordRules.isArchived(incoming))
                    report.recordsAdded += 1
                    report.accounts[identity.account, default: AccountActivity()].added += 1
                    touched.insert(folder)
                    if context.holds(identity.account) {
                        appeared = true
                        report.recordsAppeared += 1
                    }
                } catch {
                    report.problems.append("\(path): \(error.localizedDescription)")
                }
            case (let record?, let parts?):
                let mineArchived = RecordRules.isArchived(record.object)
                if parts.count == 1 && parts[0].oid == record.oid {
                    index.files[path] = entry(parts, mineArchived)
                    if let transcript = record.object["cliSessionId"] as? String {
                        index.setFollow(transcript, false)
                    }
                    continue
                }
                guard let data = contents[path], let incoming = RecordRules.decode(data) else {
                    report.problems.append(say("\(path): the remote record couldn't be read", "\(path): uzaktaki kayıt okunamadı"))
                    continue
                }
                let mine = RecordProgress(record.object)
                let theirs = RecordProgress(incoming)
                var lead = RecordRules.further(remote: theirs, local: mine)
                if let transcript = mine.current, transcript == theirs.current {
                    if context.localAhead.contains(transcript) { lead = .local }
                    if context.remoteAhead.contains(transcript) { lead = .remote }
                }
                if lead == nil, let base, !base.gone {
                    let baseOID = base.parts.first.flatMap { $0.split(separator: ":").last.map(String.init) }
                    if base.parts == parts.tokens {
                        lead = .local
                    } else if baseOID == record.oid {
                        lead = .remote
                    }
                }
                if mine.current.map({ index.follows($0) }) ?? false {
                    lead = .remote
                }
                if lead == .both, let base, !base.gone {
                    let conversation = { (object: [String: Any]) in RecordRules.values(object, RecordRules.conversationKeys) }
                    if base.parts.first.flatMap({ $0.split(separator: ":").last.map(String.init) }) == record.oid {
                        lead = .remote
                    } else if base.parts == parts.tokens {
                        lead = .local
                    } else if let data = prep.bases[path], let earlier = RecordRules.decode(data), let shared = RecordRules.decode(record.portable) {
                        if RecordRules.sameAll(conversation(shared), conversation(earlier)) {
                            lead = .remote
                        } else if RecordRules.sameAll(conversation(incoming), conversation(earlier)) {
                            lead = .local
                        }
                    }
                }
                if lead == .both {
                    let remoteWins = (theirs.lastActivity ?? 0, theirs.current ?? "") > (mine.lastActivity ?? 0, mine.current ?? "")
                    let winner = (remoteWins ? theirs.current : mine.current) ?? ""
                    let loser = (remoteWins ? mine.current : theirs.current) ?? ""
                    if context.holds(identity.account) {
                        report.recordsWaiting += 1
                        deferred.insert(path)
                        continue
                    }
                    let loserHere = transcripts.contains(loser)
                    let loserSomewhere = loserHere || context.remoteTranscripts.contains(loser)
                    if context.blocked.contains(winner) || context.blocked.contains(loser) || (remoteWins && !transcripts.contains(winner))
                        || (loserSomewhere && !loserHere) {
                        report.recordsPending += 1
                        deferred.insert(path)
                        continue
                    }
                    if loserSomewhere {
                        snapshot(stamp)
                        do {
                            let source = remoteWins ? record.object : RecordRules.localized(incoming, home: paths.home)
                            let host = remoteWins ? context.host : (parts.last?.host ?? say("other Mac", "öteki Mac"))
                            if let note = try fork(source, original: identity.session, loser: loser, winner: remoteWins ? incoming : record.object,
                                                   folder: folder, account: identity.account, organization: identity.organization, host: host, keptLocal: !remoteWins) {
                                notes.append(note)
                            }
                        } catch {
                            report.problems.append("\(path): \(error.localizedDescription)")
                            deferred.insert(path)
                            continue
                        }
                    }
                    lead = remoteWins ? .remote : .local
                }
                let mineShared = RecordRules.decode(record.portable) ?? [:]
                let baseOID = base.flatMap { $0.gone ? nil : $0.parts.first.flatMap { $0.split(separator: ":").last.map(String.init) } }
                let earlier: [String: Any]? = baseOID == nil ? nil : (baseOID == record.oid ? mineShared : prep.bases[path].flatMap(RecordRules.decode))
                let composed = RecordRules.compose(mine: mineShared, theirs: incoming, base: earlier, lead: lead)
                let matchesRemote = RecordRules.same(composed, incoming)
                if RecordRules.same(composed, mineShared) {
                    if matchesRemote {
                        index.files[path] = entry(parts, mineArchived)
                    } else {
                        send(path, record.portable, mineArchived)
                    }
                    continue
                }
                let transcript = composed["cliSessionId"] as? String ?? ""
                if context.holds(identity.account) {
                    if RecordRules.needsRestart(mineShared, composed) { report.recordsWaiting += 1 }
                    deferred.insert(path)
                    continue
                }
                if transcript != (mine.current ?? "") && (context.blocked.contains(transcript) || !transcripts.contains(transcript)) {
                    report.recordsPending += 1
                    deferred.insert(path)
                    continue
                }
                snapshot(stamp)
                do {
                    var desired = RecordRules.merged(incoming: RecordRules.localized(composed, home: paths.home), existing: record.object)
                    RecordRules.stateKeys.forEach { desired[$0] = composed[$0] }
                    try write(desired, to: record.url, replacing: record.mtime)
                    refreshed[path] = changedGroups(record.object, desired)
                    if matchesRemote {
                        index.files[path] = entry(parts, RecordRules.isArchived(desired))
                    } else if let portable = RecordRules.encode(RecordRules.portable(desired, home: paths.home)) {
                        send(path, portable, RecordRules.isArchived(desired))
                    }
                    if transcript != (mine.current ?? "") { index.setFollow(transcript, false) }
                    report.recordsUpdated += 1
                    report.accounts[identity.account, default: AccountActivity()].updated += 1
                    touched.insert(folder)
                } catch {
                    report.problems.append("\(path): \(error.localizedDescription)")
                }
            }
        }
        local = load().filter { !skipped($0.value.object) }
        var copies: [String: [LocalRecord]] = [:]
        for record in local.values {
            if let identity = RecordSync.identity(record.path) { copies[identity.session, default: []].append(record) }
        }
        let closed = Dictionary(grouping: loadParked().values.filter { local[$0.path] == nil && !skipped($0.object) }) { RecordSync.identity($0.path)?.session ?? "" }
        var agreed = index.shared ?? [:]
        let synced = Set(index.files.filter { !$0.value.gone }.keys)
        for (session, group) in copies.sorted(by: { $0.key < $1.key }) {
            let records = group.sorted { $0.path < $1.path }
            var chosen: [String: Any?] = [:]
            var divergent: [LocalRecord] = []
            var winnerObject: [String: Any] = [:]
            var kept = Set<String>()
            let ahead = { (one: LocalRecord, other: LocalRecord) in
                RecordRules.further(remote: RecordProgress(one.object), local: RecordProgress(other.object)) == .remote
            }
            let leader = closed[session]?.filter { away in records.allSatisfy { ahead(away, $0) } }.sorted { $0.path < $1.path }
                .reduce(nil) { (best: LocalRecord?, next) in best.map { ahead(next, $0) ? next : $0 } ?? next }
            for (kind, keys) in RecordRules.sharedKeys.enumerated() {
                let name = String(kind)
                let distinct = Set(records.map { RecordRules.canonical(RecordRules.values($0.object, keys)) })
                if kind == 0, let leader {
                    winnerObject = leader.object
                    for key in keys { chosen[key] = leader.object[key] }
                    continue
                }
                guard distinct.count > 1 else {
                    if kind > 0, let first = records.first { agreed[session, default: [:]][name] = RecordRules.digest(first.object, kind) }
                    continue
                }
                var winner = records[0]
                if kind == 0 {
                    let moved = Set(records.filter { record in
                        if refreshed[record.path]?.contains(0) == true || !synced.contains(record.path) { return true }
                        guard let data = prep.bases[record.path] else { return false }
                        guard let earlier = RecordRules.decode(data), let shared = RecordRules.decode(record.portable) else { return true }
                        return !RecordRules.sameAll(RecordRules.values(shared, keys), RecordRules.values(earlier, keys))
                    }.map(\.path))
                    let relation = { (candidate: LocalRecord, current: LocalRecord) -> Lead? in
                        let lead = RecordRules.further(remote: RecordProgress(candidate.object), local: RecordProgress(current.object))
                        let (one, two) = (moved.contains(candidate.path), moved.contains(current.path))
                        return lead == .both && one != two ? (one ? .remote : .local) : lead
                    }
                    for record in records.dropFirst() {
                        let (theirs, mine) = (RecordProgress(record.object), RecordProgress(winner.object))
                        switch relation(record, winner) {
                        case .remote?:
                            winner = record
                        case .both?:
                            if (theirs.lastActivity ?? 0, theirs.current ?? "") > (mine.lastActivity ?? 0, mine.current ?? "") { winner = record }
                        default:
                            break
                        }
                    }
                    winnerObject = winner.object
                    divergent = records.filter { record in record.path != winner.path && relation(winner, record) == .both }
                } else {
                    let changed = Set(records.filter { record in
                        if refreshed[record.path]?.contains(kind) == true { return true }
                        guard let data = prep.bases[record.path], let earlier = RecordRules.decode(data),
                              let shared = RecordRules.decode(record.portable) else { return false }
                        return !RecordRules.sameAll(RecordRules.values(shared, keys), RecordRules.values(earlier, keys))
                    }.map(\.path))
                    let previous = agreed[session]?[name]
                    let better = { (first: LocalRecord, second: LocalRecord) -> Bool in
                        let (one, two) = (changed.contains(first.path), changed.contains(second.path))
                        if one != two { return one }
                        if let timed = RecordRules.timed(kind, first.object, second.object) { return timed }
                        if let previous {
                            let (here, there) = (RecordRules.digest(first.object, kind) == previous, RecordRules.digest(second.object, kind) == previous)
                            if here != there { return here }
                        }
                        return RecordRules.settle(kind, first.object, second.object)
                    }
                    for record in records.dropFirst() where better(record, winner) {
                        winner = record
                    }
                    agreed[session, default: [:]][name] = RecordRules.digest(winner.object, kind)
                }
                for key in keys { chosen[key] = winner.object[key] }
            }
            for record in divergent where !deferred.contains(record.path) {
                guard let identity = RecordSync.identity(record.path), let folder = folder(record.path), !context.holds(identity.account) else { continue }
                let loser = RecordProgress(record.object).current ?? ""
                guard transcripts.contains(loser), !context.blocked.contains(loser) else {
                    kept.insert(record.path)
                    continue
                }
                snapshot(stamp)
                do {
                    if let note = try fork(record.object, original: session, loser: loser, winner: winnerObject, folder: folder,
                                           account: identity.account, organization: identity.organization, host: context.host, keptLocal: false) {
                        notes.append(note)
                    }
                } catch {
                    kept.insert(record.path)
                    report.problems.append("\(record.path): \(error.localizedDescription)")
                }
            }
            guard !chosen.isEmpty else { continue }
            for record in records where !deferred.contains(record.path) {
                var desired = record.object
                for (key, value) in chosen where !(kept.contains(record.path) && RecordRules.conversationKeys.contains(key)) {
                    if let value { desired[key] = value } else { desired.removeValue(forKey: key) }
                }
                guard let identity = RecordSync.identity(record.path), let folder = folder(record.path),
                      !RecordRules.sameAll(chosen.keys.map { desired[$0] }, chosen.keys.map { record.object[$0] }) else {
                    if kept.contains(record.path) { report.recordsPending += 1 }
                    continue
                }
                if context.holds(identity.account) {
                    if RecordRules.needsRestart(record.object, desired) { report.recordsWaiting += 1 }
                    continue
                }
                let transcript = desired["cliSessionId"] as? String ?? ""
                if transcript != (record.object["cliSessionId"] as? String ?? "") && (context.blocked.contains(transcript) || !transcripts.contains(transcript)) {
                    report.recordsPending += 1
                    continue
                }
                if kept.contains(record.path) { report.recordsPending += 1 }
                snapshot(stamp)
                do {
                    try write(desired, to: record.url, replacing: record.mtime)
                    if let portable = RecordRules.encode(RecordRules.portable(desired, home: paths.home)) {
                        send(record.path, portable, RecordRules.isArchived(desired))
                    }
                    report.recordsShared += 1
                    report.accounts[identity.account, default: AccountActivity()].updated += 1
                    touched.insert(folder)
                } catch {
                    report.problems.append("\(record.path): \(error.localizedDescription)")
                }
            }
        }
        let present = Set(copies.keys).union(parked.keys.compactMap { RecordSync.identity($0)?.session })
        agreed = agreed.filter { present.contains($0.key) }
        index.shared = agreed
        for note in notes where !report.forks.contains(where: { $0.fork == note.fork }) {
            report.forks.append(note)
        }
        for folder in touched where !context.holds(folder.deletingLastPathComponent().lastPathComponent) {
            refreshArchiveIndex(folder)
        }
        if appeared { report.needsRestart = true }
        return uploads
    }
}
