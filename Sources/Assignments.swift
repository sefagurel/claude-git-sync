import Foundation

struct SessionRow: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var folder: String
    var lastActivity: Int64
    var host: String?
    var on: Set<String>
    var parked: Set<String>
    var transcripts: Set<String>
    var parent: String?
    var depth = 0
    var orphan = false
    var fork = false
    var originAccount: String?
    var originEmail: String?
    var originHost: String?
    var originHome: String?
    var detached: Set<String> = []
    var coming: Set<String> = []
    var turns: Int?
    var created: Int64?
    var archived = false
    var pinned = false
    var pinnedItself = false
    var aside: Set<String> = []
    var hiddenCopy = false
    var pinnedFromParent = false
    var inParent = false
    var adopted = false
    var size: Int64?
    var folderMissing = false
    var sessions: Set<String> = []

    var talkHere = false
    var keptHere = false

    var onlyRemote: Bool { !talkHere && host != nil }
    var onlyHere: Bool { talkHere && host == nil }
}

struct Assignment: Hashable {
    var row: String
    var account: String
    var on: Bool
}

struct ArchiveChange: Hashable {
    var row: String
    var archived: Bool
}

struct AssignResult {
    var added = 0
    var restored = 0
    var removed = 0
    var archived = 0
    var unarchived = 0
    var problems: [String] = []
    var failed: [Assignment] = []
    var failedArchive: [ArchiveChange] = []
    var appeared = 0
}

struct Assigner {
    let paths: AppPaths
    let layout: Layout
    let adopts: Bool

    init(paths: AppPaths, adopts: Bool = true) {
        self.paths = paths
        self.adopts = adopts
        layout = Layout(paths: paths)
    }

    private static func activity(_ record: LocalRecord) -> Int64 {
        (record.object["lastActivityAt"] as? NSNumber)?.int64Value ?? 0
    }

    static func family(of id: String, in rows: [SessionRow], account: String? = nil) -> [SessionRow] {
        var members: [SessionRow] = []
        var ids: Set<String> = [id]
        for row in rows where row.id == id || (row.parent.map(ids.contains) ?? false) {
            if row.id != id, let account, row.detached.contains(account) { continue }
            ids.insert(row.id)
            members.append(row)
        }
        return members
    }

    func rows(incoming: [String: LocalRecord] = [:], origins: [String: Origin] = [:], hosts: [String: String] = [:]) -> [SessionRow] {
        let records = RecordSync(paths: paths, layout: layout)
        return rows(active: records.load(), parked: records.loadParked(), incoming: incoming, extraOrigins: origins, extraHosts: hosts)
    }

    private struct Section {
        var open: Bool
        var stamp: Int64
        var activity: Int64
        var archived: Bool

        mutating func take(_ other: Section) {
            if other.stamp > stamp {
                stamp = other.stamp
                archived = other.archived
            } else if other.stamp == stamp {
                archived = archived || other.archived
            }
            open = open || other.open
            activity = max(activity, other.activity)
        }
    }

    private struct Group {
        var row: SessionRow
        var sessions: Set<String> = []
        var origin: (session: String, fork: Bool)?
        var source: String?
        var linked: Set<String> = []
        var accounts: Set<String> = []
        var sections: [String: Section] = [:]
        var pinned: (open: Bool, closed: Bool) = (false, false)

        var archived: Bool {
            let rank = { (section: Section) in (section.open ? 1 : 0, section.activity) }
            guard let lead = sections.values.map(rank).max(by: <) else { return false }
            return sections.values.contains { rank($0) == lead && $0.archived }
        }

        mutating func take(_ session: String, _ section: Section) {
            if sections[session] == nil { sections[session] = section } else { sections[session]?.take(section) }
        }
    }

    private func rows(active: [String: LocalRecord], parked: [String: LocalRecord], incoming: [String: LocalRecord] = [:],
                      extraOrigins: [String: Origin] = [:], extraHosts: [String: String] = [:]) -> [SessionRow] {
        var groups: [Int: Group] = [:]
        var owner: [String: Int] = [:]
        var next = 0
        let ordered = active.values.sorted { $0.path < $1.path }.map { ($0, 0) } + parked.values.sorted { $0.path < $1.path }.map { ($0, 1) }
            + incoming.values.sorted { $0.path < $1.path }.map { ($0, 2) }
        let hidden = HiddenAccounts(paths: paths).ids()
        for (record, kind) in ordered {
            let isParked = kind == 1
            let isComing = kind == 2
            guard let account = RecordSync.identity(record.path)?.account else { continue }
            let isAside = hidden.contains(account)
            let isOpen = kind == 0 && !isAside
            let ids = RecordRules.transcripts(record.object)
            guard let current = ids.first else { continue }
            let hits = Set(ids.compactMap { owner[$0] }).sorted()
            var key = hits.first ?? 0
            if hits.isEmpty {
                next += 1
                key = next
                groups[key] = Group(row: SessionRow(id: current, title: "", folder: "", lastActivity: -1, host: nil, on: [], parked: [], transcripts: []))
            }
            guard var group = groups[key] else { continue }
            for other in hits.dropFirst() {
                guard let extra = groups.removeValue(forKey: other) else { continue }
                group.row.on.formUnion(extra.row.on)
                group.row.parked.formUnion(extra.row.parked)
                group.row.coming.formUnion(extra.row.coming)
                group.row.aside.formUnion(extra.row.aside)
                group.row.hiddenCopy = group.row.hiddenCopy || extra.row.hiddenCopy
                group.row.transcripts.formUnion(extra.row.transcripts)
                group.row.turns = [group.row.turns, extra.row.turns].compactMap { $0 }.max()
                group.row.created = [group.row.created, extra.row.created].compactMap { $0 }.min()
                extra.sections.forEach { group.take($0.key, $0.value) }
                group.sessions.formUnion(extra.sessions)
                group.linked.formUnion(extra.linked)
                group.accounts.formUnion(extra.accounts)
                group.pinned = (group.pinned.open || extra.pinned.open, group.pinned.closed || extra.pinned.closed)
                if extra.row.lastActivity > group.row.lastActivity {
                    (group.row.id, group.row.title, group.row.folder, group.row.lastActivity) = (extra.row.id, extra.row.title, extra.row.folder, extra.row.lastActivity)
                    group.origin = extra.origin ?? group.origin
                    group.source = extra.source ?? group.source
                } else {
                    if group.origin == nil { group.origin = extra.origin }
                    if group.source == nil { group.source = extra.source }
                }
            }
            group.row.transcripts.formUnion(ids)
            if let turns = (record.object["completedTurns"] as? NSNumber)?.intValue { group.row.turns = max(group.row.turns ?? 0, turns) }
            if let created = (record.object["createdAt"] as? NSNumber)?.int64Value { group.row.created = min(group.row.created ?? created, created) }
            let archiveStamp = ((record.object["archivedInTerminalAtMs"] ?? record.object["archiveSetAtMs"]) as? NSNumber)?.int64Value ?? -1
            let archived = record.object["isArchived"] as? Bool == true
            group.take(record.object["sessionId"] as? String ?? record.path, Section(open: !isParked && !isAside, stamp: archiveStamp, activity: Assigner.activity(record), archived: archived))
            if let session = record.object["sessionId"] as? String { group.sessions.insert(session) }
            if RecordRules.isPinned(record.object) {
                if isOpen { group.pinned.open = true } else { group.pinned.closed = true }
            }
            if isAside {
                group.row.hiddenCopy = true
                if kind == 0 { group.row.aside.insert(account) }
            } else if isParked {
                group.row.parked.insert(account)
            } else if isComing {
                group.row.coming.insert(account)
            } else {
                group.row.on.insert(account)
            }
            let origin = RecordRules.origin(record.object)
            let source = RecordRules.forkSource(record.object)
            group.accounts.insert(account)
            if origin != nil { group.linked.insert(account) }
            let activity = Assigner.activity(record)
            if activity > group.row.lastActivity && (isOpen || group.row.on.isEmpty) {
                group.row.id = current
                group.row.title = (record.object["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? String(current.prefix(8))
                group.row.folder = record.object["cwd"] as? String ?? ""
                group.row.lastActivity = activity
                group.origin = origin ?? group.origin
                group.source = source ?? group.source
            } else {
                if group.origin == nil { group.origin = origin }
                if group.source == nil { group.source = source }
            }
            groups[key] = group
            group.row.transcripts.forEach { owner[$0] = key }
        }
        for (key, group) in groups { groups[key]?.row.archived = group.archived }
        let stored = (try? Data(contentsOf: paths.hostsFile)) ?? paths.earlier("hosts").flatMap { try? Data(contentsOf: $0) }
        var hosts = stored.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        hosts.merge(extraHosts) { mine, _ in mine }
        var origins = OriginSync(paths: paths, layout: layout).load()
        for (session, origin) in extraOrigins where origins[session] == nil {
            origins[session] = OriginEntry(origin: origin, oid: nil)
        }
        let emails = EmailFinder.cached(paths)
        var home: [String: Int] = [:]
        for (key, group) in groups {
            group.sessions.forEach { home[$0] = key }
        }
        var parent: [Int: Int] = [:]
        var stemmed = Set<Int>()
        for (key, group) in groups {
            guard let origin = group.origin else { continue }
            if let target = home[origin.session] {
                if target != key { parent[key] = target }
            } else if let source = group.source, let target = home[source], target != key {
                parent[key] = target
                stemmed.insert(key)
            }
        }
        let containment = adopts ? Containment.load(paths) : Containment()
        let sizes = containment.sizes(paths, layout)
        let copied = { (key: Int) in groups[key].map { containment.unchanged($0.sessions, $0.row.transcripts, sizes) } ?? false }
        let intact = { (key: Int) in groups[key].map { containment.intact($0.sessions, $0.row.transcripts, sizes) } ?? false }
        var adopted = Set<Int>()
        for key in groups.keys.sorted() where parent[key] == nil && copied(key) {
            let hosts = (groups[key]?.sessions ?? []).sorted().flatMap { containment.hosts[$0] ?? [] }.compactMap { home[$0] }.filter(intact)
            let free = hosts.filter { host in
                var cursor: Int? = host
                var seen = Set<Int>()
                while let at = cursor, seen.insert(at).inserted {
                    if at == key { return false }
                    cursor = parent[at]
                }
                return true
            }
            let open = { (host: Int) in groups[host].map { !$0.row.on.isEmpty && !$0.row.archived } ?? false }
            guard let target = free.first(where: open) ?? free.first(where: { !(groups[$0]?.row.on.isEmpty ?? true) }) ?? free.first else { continue }
            parent[key] = target
            adopted.insert(key)
        }
        for key in groups.keys.sorted() {
            var seen: Set<Int> = [key]
            var cursor = key
            while let up = parent[cursor] {
                if !seen.insert(up).inserted {
                    parent[cursor] = nil
                    break
                }
                cursor = up
            }
        }
        var children: [Int: [Int]] = [:]
        for (key, up) in parent {
            children[up, default: []].append(key)
        }
        var weights: [Int: Int64] = [:]
        func weight(_ key: Int) -> Int64 {
            if let known = weights[key] { return known }
            let own = groups[key]?.row.lastActivity ?? 0
            let total = (children[key] ?? []).reduce(own) { max($0, weight($1)) }
            weights[key] = total
            return total
        }
        let newestFirst = { (first: Int, second: Int) -> Bool in
            let (a, b) = (weight(first), weight(second))
            return a == b ? (groups[first]?.row.id ?? "") < (groups[second]?.row.id ?? "") : a > b
        }
        var result: [SessionRow] = []
        func emit(_ key: Int, depth: Int, under: String?) {
            guard let group = groups[key] else { return }
            var row = group.row
            row.parked.subtract(row.on)
            row.coming.subtract(row.on)
            row.host = hosts[row.id] ?? row.transcripts.sorted().compactMap { hosts[$0] }.first
            row.parent = under
            row.depth = depth
            row.orphan = under == nil && group.origin != nil
            row.fork = under != nil && !adopted.contains(key) && (group.origin?.fork == true || stemmed.contains(key))
            row.adopted = adopted.contains(key)
            if let up = parent[key], let above = groups[up]?.sessions, copied(key), intact(up) {
                row.inParent = group.sessions.contains { !Set(containment.inside[$0] ?? []).isDisjoint(with: above) }
            }
            row.detached = under == nil || row.adopted ? [] : group.accounts.subtracting(group.linked)
            row.sessions = group.sessions
            row.pinnedItself = row.on.isEmpty ? group.pinned.closed : group.pinned.open
            let known = group.sessions.sorted().compactMap { origins[$0]?.origin }
            if let origin = known.min(by: { ($0.createdAt ?? .max) < ($1.createdAt ?? .max) }) {
                row.originEmail = origin.email
                row.originAccount = origin.account ?? origin.email.flatMap { found in emails.first { $0.value.lowercased() == found.lowercased() }?.key }
                row.originHost = origin.host
                row.originHome = origin.host == nil ? origin.home : nil
            }
            result.append(row)
            for child in (children[key] ?? []).sorted(by: newestFirst) {
                emit(child, depth: depth + 1, under: row.id)
            }
        }
        for root in groups.keys.filter({ parent[$0] == nil }).sorted(by: newestFirst) {
            let start = result.count
            emit(root, depth: 0, under: nil)
            let pinned = result[start...].contains { $0.pinnedItself && !$0.on.isEmpty } || result[start].pinnedItself
            for index in start..<result.count {
                let row = result[index]
                let below = result[(index + 1)...].prefix { $0.depth > row.depth }
                result[index].pinned = pinned
                result[index].pinnedFromParent = pinned && !row.pinnedItself && row.parent != nil && !below.contains { $0.pinnedItself && !$0.on.isEmpty }
            }
        }
        return result
    }

    func apply(_ changes: [Assignment], claudeRunning: Bool) throws -> AssignResult {
        try FileOps.ensureDirectory(paths.state)
        let lock = try FileLock(paths.lockFile, wait: 15)
        defer { lock.release() }
        let records = RecordSync(paths: paths, layout: layout)
        let context = RecordContext(claudeRunning: claudeRunning, openAccount: AccountDirectory.openAccount(paths), blocked: [], localAhead: [], remoteAhead: [])
        var active = records.load()
        var parked = records.loadParked()
        let table = rows(active: active, parked: parked)
        let present = Scanner(paths: paths, layout: layout).transcripts()
        let owner = { (record: LocalRecord) in RecordSync.identity(record.path)?.account }
        let parts = { (records: [LocalRecord]) in Set(records.flatMap { RecordRules.transcripts($0.object) }).intersection(present) }
        let newestFirst = { (first: LocalRecord, second: LocalRecord) in
            (Assigner.activity(first), first.path) > (Assigner.activity(second), second.path)
        }
        var result = AssignResult()
        var touched = Set<URL>()
        func bring(_ sources: [LocalRecord], to account: String, shown: [LocalRecord], opening: Bool) throws {
            var needed = opening && shown.isEmpty
            var covered = parts(shown)
            var taken = Set(active.values.filter { owner($0) == account }.compactMap { RecordSync.identity($0.path)?.session })
            for source in sources.sorted(by: newestFirst) {
                guard let session = RecordSync.identity(source.path)?.session,
                      needed || (!taken.contains(session) && !parts([source]).isSubset(of: covered)) else { continue }
                guard let organization = AccountDirectory.mainOrganization(paths, account: account) else {
                    throw Failure(say("this account has no session folder on this Mac; open Claude once with it", "bu hesabın bu Mac'te oturum klasörü yok; hesapla Claude'u bir kez açın"))
                }
                let folder = paths.records.appendingPathComponent(account, isDirectory: true).appendingPathComponent(organization, isDirectory: true)
                guard opening || !records.isDeleted(source, in: folder) else { continue }
                let name = "local_\(session).json"
                let path = "\(Layout.recordsRoot)/\(account)/\(organization)/\(name)"
                var copy = source.object.filter { !RecordRules.isAccountBound($0.key) }
                if RecordRules.isPinned(source.object) { copy["isStarred"] = true }
                try records.write(copy, to: folder.appendingPathComponent(name), replacing: nil)
                records.clearMarks(folder, [session] + RecordRules.transcripts(copy))
                active[path] = records.read(folder.appendingPathComponent(name), path: path)
                touched.insert(folder)
                taken.insert(session)
                covered.formUnion(parts([source]))
                needed = false
                result.added += 1
                if context.holds(account) { result.appeared += 1 }
            }
        }
        records.snapshot(FileOps.stamp())
        for change in changes {
            guard let row = table.first(where: { $0.id == change.row || $0.transcripts.contains(change.row) }) else {
                result.problems.append(say("\(change.row.prefix(8)): session not found", "\(change.row.prefix(8)): oturum bulunamadı"))
                result.failed.append(change)
                continue
            }
            let fits = { (record: LocalRecord) in !row.transcripts.isDisjoint(with: RecordRules.transcripts(record.object)) }
            let here = active.values.filter { owner($0) == change.account && fits($0) }
            let open = active.values.filter { owner($0) != change.account && fits($0) }
            do {
                if !change.on {
                    guard here.isEmpty || !context.holds(change.account) else {
                        result.problems.append(say("\(row.title): it can't be removed while Claude is signed in to this account", "\(row.title): Claude bu hesapla açıkken oturum listeden çıkarılamaz"))
                        result.failed.append(change)
                        continue
                    }
                    let hidden = here.filter { !parts([$0]).isSubset(of: parts(open)) }
                    for account in Set(open.compactMap(owner)).sorted() where !hidden.isEmpty {
                        try bring(hidden, to: account, shown: open.filter { owner($0) == account }, opening: false)
                    }
                    for record in here {
                        try records.park(record)
                        active[record.path] = nil
                        if let url = records.parkedURL(record.path) { parked[record.path] = records.read(url, path: record.path) }
                        touched.insert(record.url.deletingLastPathComponent())
                        result.removed += 1
                    }
                } else if here.isEmpty {
                    var shown: [LocalRecord] = []
                    for record in parked.values.filter({ owner($0) == change.account && fits($0) }).sorted(by: { $0.path < $1.path }) {
                        guard let folder = records.folder(record.path) else { continue }
                        try records.unpark(record)
                        parked[record.path] = nil
                        active[record.path] = records.read(folder.appendingPathComponent(record.url.lastPathComponent), path: record.path)
                        shown.append(record)
                        touched.insert(folder)
                        result.restored += 1
                        if context.holds(change.account) { result.appeared += 1 }
                    }
                    let sources = open.isEmpty ? parked.values.filter(fits) : open
                    guard !shown.isEmpty || !sources.isEmpty else {
                        result.problems.append(say("\(row.title): no record found to copy", "\(row.title): kopyalanacak kayıt bulunamadı"))
                        result.failed.append(change)
                        continue
                    }
                    try bring(sources, to: change.account, shown: shown, opening: true)
                }
            } catch {
                result.problems.append("\(row.title): \(error.localizedDescription)")
                result.failed.append(change)
            }
        }
        for folder in touched where !context.holds(folder.deletingLastPathComponent().lastPathComponent) {
            records.refreshArchiveIndex(folder)
        }
        return result
    }

    func archive(_ changes: [ArchiveChange], claudeRunning: Bool) throws -> AssignResult {
        try FileOps.ensureDirectory(paths.state)
        let lock = try FileLock(paths.lockFile, wait: 15)
        defer { lock.release() }
        let records = RecordSync(paths: paths, layout: layout)
        let context = RecordContext(claudeRunning: claudeRunning, openAccount: AccountDirectory.openAccount(paths), blocked: [], localAhead: [], remoteAhead: [])
        let active = records.load()
        let parked = records.loadParked()
        let table = rows(active: active, parked: parked)
        var result = AssignResult()
        var touched = Set<URL>()
        records.snapshot(FileOps.stamp())
        let now = NSNumber(value: Int64(Date().timeIntervalSince1970 * 1000))
        for change in changes {
            guard let row = table.first(where: { $0.id == change.row || $0.transcripts.contains(change.row) }) else {
                result.problems.append(say("\(change.row.prefix(8)): session not found", "\(change.row.prefix(8)): oturum bulunamadı"))
                result.failedArchive.append(change)
                continue
            }
            let fits = { (record: LocalRecord) in !row.transcripts.isDisjoint(with: RecordRules.transcripts(record.object)) }
            let here = active.values.filter(fits)
            guard !here.isEmpty else {
                result.problems.append(say("\(row.title): it isn't in any account on this Mac; add it to an account first", "\(row.title): bu Mac'te hiçbir hesapta açık değil; önce bir hesapta açın"))
                result.failedArchive.append(change)
                continue
            }
            guard !here.contains(where: { context.holds(RecordSync.identity($0.path)?.account ?? "") }) else {
                result.problems.append(say("\(row.title): the archive state can't be changed while Claude is signed in to this session's account", "\(row.title): Claude bu oturumun hesabıyla açıkken arşiv değiştirilemez"))
                result.failedArchive.append(change)
                continue
            }
            do {
                for record in here + parked.values.filter(fits) {
                    var object = record.object
                    object["isArchived"] = change.archived
                    object["archiveSetAtMs"] = now
                    object.removeValue(forKey: "archivedInTerminalAtMs")
                    try records.write(object, to: record.url, replacing: record.mtime)
                    if active[record.path] != nil { touched.insert(record.url.deletingLastPathComponent()) }
                }
                if change.archived { result.archived += 1 } else { result.unarchived += 1 }
            } catch {
                result.problems.append("\(row.title): \(error.localizedDescription)")
                result.failedArchive.append(change)
            }
        }
        for folder in touched where !context.holds(folder.deletingLastPathComponent().lastPathComponent) {
            records.refreshArchiveIndex(folder)
        }
        return result
    }
}
