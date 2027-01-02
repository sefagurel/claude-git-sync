import Foundation

struct SyncOptions {
    var partSize: Int64 = 16 * 1024 * 1024
    var batchBytes: Int64 = 256 * 1024 * 1024
    var claudeRunning: Bool?
    var dryRun = false
    var host = GitStore.hostName
}

enum SyncPhase: String {
    case checking
    case reading
    case scanning
    case planning
    case downloading
    case writing
    case records
    case preparing
    case pushing

    var label: String {
        switch self {
        case .checking: return say("Checking \(Place.repo)", "\(Place.repo.headed) denetleniyor")
        case .reading: return say("Reading the state \(Place.on)", "\(Place.on.headed)ki durum okunuyor")
        case .scanning: return say("Scanning the sessions on this Mac", "Bu Mac'teki konuşmalar taranıyor")
        case .planning: return say("Working out the differences", "Farklar hesaplanıyor")
        case .downloading: return say("Pulling", "İndiriliyor")
        case .writing: return say("Writing the pulled parts", "İnen parçalar yerine ekleniyor")
        case .records: return say("Syncing session records", "Oturum kayıtları eşitleniyor")
        case .preparing: return say("Preparing new parts", "Yeni parçalar hazırlanıyor")
        case .pushing: return say("Pushing \(Place.to)", "\(Place.to.headed) gönderiliyor")
        }
    }
}

struct AccountProgress {
    var downloadTotal: Int64 = 0
    var downloadDone: Int64 = 0
    var uploadTotal: Int64 = 0
    var uploadDone: Int64 = 0
    var downloadSessions = 0
    var uploadSessions = 0
}

struct SyncProgress {
    var phase = SyncPhase.checking
    var accounts: [String: AccountProgress] = [:]
    var downloadTotal: Int64 = 0
    var downloadDone: Int64 = 0
    var downloadSessions = 0
    var uploadTotal: Int64 = 0
    var uploadDone: Int64 = 0
    var uploadSessions = 0
    var speed = ""
}

struct SessionFlow {
    var up: Int64 = 0
    var down: Int64 = 0
    var fork = false
    var live = false
    var onlyHere = false
    var onlyThere = false
    var dormant = false
    var folder = false
    var busy = false
}

struct SessionTurns {
    var here: Int?
    var there: Int?
}

struct SyncPreview {
    var flows: [String: SessionFlow] = [:]
    var turns: [String: SessionTurns] = [:]
    var owners: [String: String] = [:]
    var incoming: [String: LocalRecord] = [:]
    /// Sessions only in the repository that the user keeps from being pulled; they stay in the list so that can be undone.
    var kept: [String: LocalRecord] = [:]
    var folders: [String] = []
    var origins: [String: Origin] = [:]
    var hosts: [String: String] = [:]
    var made = Date()

    var listed: [String: LocalRecord] { incoming.merging(kept) { mine, _ in mine } }

    static func larger(_ first: Int?, _ second: Int?) -> Int? {
        switch (first, second) {
        case let (one?, two?): return max(one, two)
        default: return first ?? second
        }
    }
}

struct SessionChange: Codable, Identifiable {
    var id: String
    var title: String?
    var folder: String
    var sent: Int64
    var received: Int64
    var state: String
    var host: String?
}

struct AccountActivity: Codable {
    var sent = 0
    var received = 0
    var sentBytes: Int64 = 0
    var receivedBytes: Int64 = 0
    var added = 0
    var updated = 0
    var uploaded = 0
    var removed = 0
}

struct SyncReport: Codable {
    var started = Date()
    var finished: Date?
    var host = ""
    var dryRun = false
    var uploadedFiles = 0
    var uploadedBytes: Int64 = 0
    var downloadedFiles = 0
    var downloadedBytes: Int64 = 0
    var matchedFiles = 0
    var pushes = 0
    var recordsSent = 0
    var recordsAdded = 0
    var recordsUpdated = 0
    var recordsWaiting = 0
    var recordsPending = 0
    var recordsAppeared = 0
    var recordsShared = 0
    var recordsForked = 0
    var recordsDeletedHere = 0
    var recordsRemoved = 0
    var recordsRestored = 0
    var removalsSent = 0
    var removalsCleared = 0
    var removalsWaiting = 0
    var originsSent = 0
    var pinsSent = 0
    var marksSent = 0
    var pinOrderSent = false
    var cuts = 0
    var cutsWaiting = 0
    var foldersMade = 0
    var forks: [ForkNote] = []
    var conflicts: [String] = []
    var live: [String] = []
    var problems: [String] = []
    var secrets: [SecretHold] = []
    var needsRestart = false
    var sent: [String: Int64] = [:]
    var received: [String: Int64] = [:]
    var folders: [String: String] = [:]
    var hosts: [String: String] = [:]
    var lastPusher: String?
    var lastPushedAt: Date?
    var sessions: [SessionChange] = []
    var accounts: [String: AccountActivity] = [:]

    var sessionsSent: Int { sessions.filter { $0.sent > 0 }.count }
    var sessionsReceived: Int { sessions.filter { $0.received > 0 }.count }

    static func load(_ url: URL) -> SyncReport? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let report = try? decoder.decode(SyncReport.self, from: data) { return report }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var stored = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let blank = try? encoder.encode(SyncReport()),
              let fresh = (try? JSONSerialization.jsonObject(with: blank)) as? [String: Any] else { return nil }
        for (key, value) in fresh where stored[key] == nil {
            stored[key] = value
        }
        guard let merged = try? JSONSerialization.data(withJSONObject: stored) else { return nil }
        return try? decoder.decode(SyncReport.self, from: merged)
    }

    func save(_ url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(self).write(to: url, options: .atomic)
    }
}

final class DownloadWriter {
    let item: Download
    private let temporary: URL
    private var handle: FileHandle?
    private var overlap = Data()
    private(set) var received = 0
    private(set) var failure: String?
    private(set) var diverged = false

    init(_ item: Download) {
        self.item = item
        let folder = item.target.deletingLastPathComponent()
        temporary = folder.appendingPathComponent("\(Layout.tempPrefix)\(getpid())-\(item.target.lastPathComponent).part")
        do {
            try FileOps.ensureDirectory(folder)
            try? FileManager.default.removeItem(at: temporary)
            if let seed = item.seed {
                guard let info = FileOps.info(seed.path), info.size == item.localSize, info.mtime == item.localMtime else {
                    throw Failure(say("changed during the sync", "eşitleme sırasında değişti"))
                }
                try FileOps.clone(seed, to: temporary)
                if item.mode == .extend && item.offset < item.localSize {
                    overlap = try FileOps.read(temporary, offset: item.offset, length: item.localSize - item.offset)
                }
                let handle = try FileHandle(forWritingTo: temporary)
                try handle.truncate(atOffset: UInt64(item.offset))
                try handle.seekToEnd()
                self.handle = handle
            } else {
                try FileOps.writePrivate(Data(), to: temporary)
                handle = try FileHandle(forWritingTo: temporary)
            }
        } catch {
            failure = error.localizedDescription
        }
    }

    func accept(_ part: Part, _ content: Data?) {
        received += 1
        guard failure == nil else { return }
        guard let content, Int64(content.count) == part.length, GitHash.blob(content) == part.oid else {
            failure = say("a part arrived missing or corrupt", "parça eksik ya da bozuk geldi")
            return
        }
        if !overlap.isEmpty {
            guard content.count >= overlap.count, content.prefix(overlap.count) == overlap else {
                failure = say("the local continuation differs from the remote one", "buradaki devam uzaktakinden farklı")
                diverged = true
                return
            }
            overlap = Data()
        }
        do {
            try handle?.write(contentsOf: content)
        } catch {
            failure = error.localizedDescription
        }
    }

    func finish(trash: URL) -> IndexEntry? {
        do {
            if let failure { throw Failure(failure) }
            guard let handle else { throw Failure(say("the temporary file couldn't be opened", "geçici dosya açılamadı")) }
            try handle.synchronize()
            try handle.close()
            guard FileOps.info(temporary.path)?.size == item.parts.totalLength else {
                throw Failure(say("size mismatch", "boyut tutmadı"))
            }
            switch item.mode {
            case .create:
                if !FileOps.moveExclusive(temporary, to: item.target) {
                    let existing = FileOps.info(item.target.path)
                    if existing?.isSymlink == true {
                        let shown = (try? FileManager.default.destinationOfSymbolicLink(atPath: item.target.path)) ?? "?"
                        throw Failure(say("the destination has a symlink that isn't followed (→ \(shown)); it doesn't point to a session file of the same name or it's outside the home folder", "hedefte izlenmeyen bir kısayol var (→ \(shown)); kısayol aynı adlı oturum dosyasını göstermiyor ya da ev klasörünün dışında"))
                    }
                    guard let existing, existing.isRegular, existing.size == item.parts.totalLength,
                          FileManager.default.contentsEqual(atPath: item.target.path, andPath: temporary.path) else {
                        throw Failure(say("the destination has a file with the same name but different content (local \(existing?.size ?? 0) bytes, incoming \(item.parts.totalLength) bytes); it will be compared in the next sync", "hedefte aynı adlı ama farklı içerikli bir dosya var (buradaki \(existing?.size ?? 0) bayt, gelen \(item.parts.totalLength) bayt); bir sonraki eşitlemede karşılaştırılacak"))
                    }
                    try? FileManager.default.removeItem(at: temporary)
                }
            case .extend, .rebase:
                guard let info = FileOps.info(item.target.path), info.size == item.localSize, info.mtime == item.localMtime else {
                    throw Failure(say("changed during the sync", "eşitleme sırasında değişti"))
                }
                if item.mode == .rebase {
                    try FileOps.moveAside(item.target, into: trash, relative: item.path)
                }
                try FileOps.moveOver(temporary, to: item.target)
            }
            guard let info = FileOps.info(item.target.path) else { throw Failure(say("the written file wasn't found", "yazılan dosya bulunamadı")) }
            return IndexEntry(size: info.size, mtime: info.mtime, parts: item.parts.tokens, gone: false)
        } catch {
            failure = error.localizedDescription
            try? handle?.close()
            try? FileManager.default.removeItem(at: temporary)
            return nil
        }
    }
}

final class SyncEngine {
    let paths: AppPaths
    let settings: Settings
    var options: SyncOptions
    var onProgress: (SyncProgress) -> Void = { _ in }
    private let layout: Layout
    private var status = SyncProgress()
    private let statusLock = NSLock()
    private var forced = Set<String>()
    private var owners: [String: Set<String>] = [:]
    private var conversations: [String: String] = [:]
    private var continued: [String: String] = [:]
    private let stopper = Stopper()
    private var attempted = Set<String>()
    private(set) var preview: SyncPreview?

    func stop() {
        stopper.stop()
    }

    private func elapsed(_ start: Date) -> String {
        String(format: say("%.1f s", "%.1f sn"), Date().timeIntervalSince(start))
    }

    private func tally(_ paths: [String]) -> [String: Int] {
        var sessions: [String: Set<String>] = [:]
        for path in paths {
            guard let session = layout.session(of: path) else { continue }
            for account in owners[session] ?? [""] {
                sessions[account, default: []].insert(conversations[session] ?? session)
            }
        }
        return sessions.mapValues(\.count)
    }

    private func shares(_ items: [(path: String, bytes: Int64)]) -> [String: Int64] {
        var totals: [String: Int64] = [:]
        for item in items {
            guard let session = layout.session(of: item.path) else { continue }
            for account in owners[session] ?? [""] {
                totals[account, default: 0] += item.bytes
            }
        }
        return totals
    }

    init(paths: AppPaths, settings: Settings, options: SyncOptions = SyncOptions()) {
        var scoped = paths
        scoped.remote = settings.remote
        self.paths = scoped
        self.settings = settings
        self.options = options
        self.layout = Layout(paths: scoped)
    }

    private func update(_ change: (inout SyncProgress) -> Void) {
        statusLock.lock()
        change(&status)
        let snapshot = status
        statusLock.unlock()
        onProgress(snapshot)
    }

    private func enter(_ phase: SyncPhase) {
        update {
            $0.phase = phase
            $0.speed = ""
        }
    }

    private func sessionCount(_ paths: [String]) -> Int {
        Set(paths.compactMap { layout.session(of: $0).map { conversations[$0] ?? $0 } }).count
    }

    static func percent(_ line: String, _ label: String) -> Double? {
        guard line.contains(label), let end = line.firstIndex(of: "%") else { return nil }
        let digits = line[..<end].reversed().prefix { $0.isNumber }.reversed()
        return Double(String(digits)).map { $0 / 100 }
    }

    static func speed(_ line: String) -> String {
        guard let bar = line.lastIndex(of: "|") else { return "" }
        let text = line[line.index(after: bar)...]
        guard let match = text.range(of: #"([0-9]+(\.[0-9]+)?) (bytes|KiB|MiB|GiB)/s"#, options: .regularExpression) else { return "" }
        let pieces = text[match].split(separator: " ")
        guard let value = Double(pieces[0]) else { return "" }
        let unit = pieces[1].replacingOccurrences(of: "/s", with: "")
        let bytes = value * (["bytes": 1, "KiB": 1024, "MiB": 1024 * 1024, "GiB": 1024 * 1024 * 1024][unit] ?? 1)
        let (amount, label): (Double, String) = bytes >= 1e9 ? (bytes / 1e9, "GB") : bytes >= 1e6 ? (bytes / 1e6, "MB") : bytes >= 1e3 ? (bytes / 1e3, "KB") : (bytes, say("bytes", "bayt"))
        return say(String(format: "%.1f %@/s", amount, label), String(format: "%.1f %@/sn", amount, label).replacingOccurrences(of: ".", with: ","))
    }

    static func megabytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes)
    }

    private func note(_ report: inout SyncReport, _ path: String, sent: Int64 = 0, received: Int64 = 0) {
        guard let session = layout.session(of: path) else { return }
        report.sent[session, default: 0] += sent
        report.received[session, default: 0] += received
        let pieces = path.split(separator: "/")
        if pieces.first == "projects", pieces.count > 1 {
            report.folders[session] = String(pieces[1])
        }
    }

    private func heldHere(_ session: String) -> Bool {
        guard options.claudeRunning ?? ClaudeApp.isRunning else { return false }
        let open = AccountDirectory.openAccount(paths)
        return RecordSync(paths: paths, layout: layout).load().values.contains { record in
            record.object["cliSessionId"] as? String == session && (open == nil || RecordSync.identity(record.path)?.account == open)
        }
    }

    private func mainTranscript(_ path: String) -> String? {
        Layout.mainTranscript(path)
    }

    func run() throws -> SyncReport {
        guard !settings.remote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure(say("No repo has been chosen for your sessions", "Konuşmaların duracağı repo seçilmedi"))
        }
        try FileOps.ensureDirectory(paths.state)
        Log.use(paths.state)
        let started = Date()
        let kind = options.dryRun ? say("check", "bakış") : say("sync", "eşitleme")
        let claude = options.claudeRunning ?? ClaudeApp.isRunning
        Log.write(say("\(kind) started · version \(Log.version) · Mac \(options.host) · repo \(settings.shown) · Claude \(claude ? "open" : "closed")", "\(kind) başladı · sürüm \(Log.version) · Mac \(options.host) · repo \(settings.shown) · Claude \(claude ? "açık" : "kapalı")"))
        do {
            let report = try work()
            Log.write(say("\(kind) finished · \(elapsed(started)) · pulled \(report.downloadedFiles) files \(SyncEngine.megabytes(report.downloadedBytes)) · pushed \(report.uploadedFiles) files \(SyncEngine.megabytes(report.uploadedBytes)) · pushes \(report.pushes) · records: sent \(report.recordsSent), added \(report.recordsAdded), updated \(report.recordsUpdated), shared \(report.recordsShared), forked \(report.recordsForked), waiting for Claude \(report.recordsWaiting), waiting for transcript \(report.recordsPending), pins \(report.pinsSent)\(report.pinOrderSent ? ", pin order sent" : ""), marks \(report.marksSent) · folders \(options.dryRun ? "to create" : "created") \(report.foldersMade) · issues \(report.problems.count)", "\(kind) bitti · \(elapsed(started)) · inen \(report.downloadedFiles) dosya \(SyncEngine.megabytes(report.downloadedBytes)) · giden \(report.uploadedFiles) dosya \(SyncEngine.megabytes(report.uploadedBytes)) · itme \(report.pushes) · kayıt: gönderilen \(report.recordsSent), eklenen \(report.recordsAdded), güncellenen \(report.recordsUpdated), ortak \(report.recordsShared), çatal \(report.recordsForked), Claude'u bekleyen \(report.recordsWaiting), dökümü beklenen \(report.recordsPending), pin \(report.pinsSent)\(report.pinOrderSent ? ", pin sırası gönderildi" : ""), işaret \(report.marksSent) · \(options.dryRun ? "açılacak" : "açılan") klasör \(report.foldersMade) · sorun \(report.problems.count)"))
            report.problems.forEach { Log.write(say("issue: \($0)", "sorun: \($0)")) }
            return report
        } catch {
            if stopper.isStopped {
                Log.write(say("\(kind) stopped · \(elapsed(started)) · everything pulled and pushed so far is saved", "\(kind) durduruldu · \(elapsed(started)) · o ana kadar inen ve giden her şey kaydedildi"))
                throw Stopped()
            }
            Log.write(say("\(kind) failed · \(elapsed(started)) · \(Log.describe(error))", "\(kind) hatayla bitti · \(elapsed(started)) · \(Log.describe(error))"))
            throw error
        }
    }

    private func work() throws -> SyncReport {
        let lock = try FileLock(paths.lockFile, wait: 15)
        defer { lock.release() }
        if let name = settings.githubName {
            enter(.checking)
            try GitHub.requireUsable(name)
        } else if let address = settings.address, !address.isLocal {
            enter(.checking)
            try Elsewhere.requirePrivate(address)
        }
        let git = try GitStore(paths: paths, remote: settings.remoteURL, host: options.host)
        git.stopper = stopper
        try git.prepare()
        var index = LocalIndex.load(paths.indexFile, remote: settings.remoteURL)
        if index.files.isEmpty, index.commit == nil, let earlier = paths.earlier("index") {
            index = LocalIndex.load(earlier, remote: settings.remoteURL)
        }
        var report = SyncReport()
        report.host = options.host
        report.dryRun = options.dryRun
        var settled = false
        var attempts = 0
        do {
            while !settled && attempts < 8 {
                try stopper.check()
                attempts += 1
                settled = try pass(git, &index, &report)
            }
        } catch {
            if !options.dryRun { try? index.save(paths.indexFile) }
            throw error
        }
        if !settled {
            report.problems.append(say("The sync couldn't finish (another Mac may be pushing at the same time); try again shortly", "Eşitleme tamamlanamadı (öteki bilgisayar aynı anda gönderiyor olabilir); biraz sonra yeniden deneyin"))
        }
        report.finished = Date()
        summarize(&report)
        if let tip = index.commit, let pusher = try? git.author(of: tip) {
            report.lastPusher = pusher.name
            report.lastPushedAt = pusher.date
        }
        if !options.dryRun {
            report.foldersMade = FolderMaker(paths: paths, layout: layout, host: options.host).make().made.count
            try index.save(paths.indexFile)
            if let identity = index.identity {
                var marks = SyncEngine.marks(paths)
                marks[identity] = index.files.keys.filter { RecordSync.marked($0) != nil }.sorted()
                try? JSONEncoder().encode(marks).write(to: paths.marksFile, options: .atomic)
            }
            report.save(paths.reportFile)
            continued.merge(report.hosts) { _, fresh in fresh }
            try? JSONEncoder().encode(continued).write(to: paths.hostsFile, options: .atomic)
        }
        git.clearScratch()
        return report
    }

    static func marks(_ paths: AppPaths) -> [String: [String]] {
        guard let data = try? Data(contentsOf: paths.marksFile),
              let marks = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        return marks
    }

    private func ensureTemplate(_ git: GitStore, _ start: String?, known: String?) throws -> (tip: String?, readme: String?) {
        var tip = start
        for _ in 0..<3 {
            var earlier = ""
            var marked = false
            var identified = false
            var verified: String?
            if let tip {
                let entries = try git.rootEntries(tip)
                identified = entries.contains { $0.name == GitHub.identityFile }
                if let readme = entries.first(where: { $0.name == "README.md" }) {
                    if readme.oid == known {
                        marked = true
                    } else if let content = try git.text(readme.oid) {
                        marked = GitHub.marks(content)
                        if !marked { earlier = content }
                    }
                    if marked { verified = readme.oid }
                }
                let strange = GitHub.strangers(entries.map(\.name))
                if !strange.isEmpty && !marked { throw Failure(GitHub.foreignText(settings.githubName ?? settings.shown, strange)) }
            }
            if marked && identified { return (tip, verified) }
            var adds: [(path: String, data: Data)] = []
            if !marked {
                let template = SyncEngine.readme
                adds.append(("README.md", Data((earlier.isEmpty ? template : earlier.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + template).utf8)))
            }
            if !identified {
                adds.append((GitHub.identityFile, Data("{\"id\":\"\(UUID().uuidString.lowercased())\"}\n".utf8)))
            }
            let importer = try git.importer()
            do {
                for item in adds { try importer.add(item.data) }
                try importer.finish()
            } catch {
                importer.abandon()
                git.clearScratch()
                throw error
            }
            let commit = try git.commit(base: tip, adds: adds.map { ($0.path, GitHash.blob($0.data)) }, removes: [], message: "Claude Git Sync: repo template")
            let outcome = try git.push(commit)
            git.clearScratch()
            if outcome == .accepted {
                return (try git.fetchTip(), marked ? verified : adds.first { $0.path == "README.md" }.map { GitHash.blob($0.data) })
            }
            tip = try git.fetchTip()
        }
        throw Failure(say("The repo template couldn't be pushed (another Mac may be pushing at the same time); try again shortly", "Depo şablonu gönderilemedi (öteki bilgisayar aynı anda gönderiyor olabilir); biraz sonra yeniden deneyin"))
    }

    static func replaced(_ index: LocalIndex, tip: String?, remote: RemoteTree) -> Bool {
        guard index.commit != nil else { return false }
        guard tip != nil else { return true }
        let kept = index.files.filter { !$0.value.gone }.map(\.key)
        return !kept.isEmpty && !kept.contains { remote[$0] != nil }
    }

    private func ensureOurs(_ git: GitStore, _ tip: String) throws {
        let entries = try git.rootEntries(tip)
        let strange = GitHub.strangers(entries.map(\.name))
        guard !strange.isEmpty else { return }
        if let readme = entries.first(where: { $0.name == "README.md" }), try git.text(readme.oid).map(GitHub.marks) == true {
            return
        }
        throw Failure(GitHub.foreignText(settings.githubName ?? settings.shown, strange))
    }

    private func pass(_ git: GitStore, _ index: inout LocalIndex, _ report: inout SyncReport) throws -> Bool {
        report.recordsWaiting = 0
        report.recordsPending = 0
        report.recordsAppeared = 0
        report.recordsShared = 0
        report.removalsWaiting = 0
        report.cutsWaiting = 0
        report.secrets = []
        enter(.reading)
        var tip = try git.fetchTip()
        if options.dryRun {
            if let tip { try ensureOurs(git, tip) }
        } else {
            let checked = try ensureTemplate(git, tip, known: index.readme)
            tip = checked.tip
            index.readme = checked.readme
        }
        let remote = try tip.map { try git.tree($0) } ?? [:]
        let identity = try tip.flatMap { try git.rootEntries($0).first { $0.name == GitHub.identityFile }?.oid }
        let other = index.identity.map { $0 != identity } ?? SyncEngine.replaced(index, tip: tip, remote: remote)
        Log.write(say("GitHub tip \(tip.map { String($0.prefix(10)) } ?? "none") · last synced tip \(index.commit.map { String($0.prefix(10)) } ?? "none") · \(index.files.count) files in the index · repo identity \(identity.map { String($0.prefix(10)) } ?? "none")\(other ? " · the index belonged to another repo and was reset" : "")", "GitHub ucu \(tip.map { String($0.prefix(10)) } ?? "yok") · son eşitlenen uç \(index.commit.map { String($0.prefix(10)) } ?? "yok") · dizinde \(index.files.count) dosya · repo kimliği \(identity.map { String($0.prefix(10)) } ?? "yok")\(other ? " · dizin bu repoya ait değil, sıfırlandı" : "")"))
        if other {
            index = LocalIndex(remote: index.remote, commit: nil, files: [:], follow: index.follow, identity: nil, readme: index.readme)
        }
        if let identity {
            if index.commit == nil, index.files.isEmpty {
                for path in SyncEngine.marks(paths)[identity] ?? [] {
                    index.files[path] = IndexEntry(size: 0, mtime: 0, parts: [], gone: false)
                }
            }
            index.identity = identity
        }
        continued = [:]
        for (path, parts) in remote {
            if let session = mainTranscript(path), let host = parts.last?.host { continued[session] = host }
        }
        enter(.scanning)
        var scan = Scanner(paths: paths, layout: layout).scan()
        Log.write(say("scan: \(scan.files.count) local files · \(scan.stale.count) leftover temporary files · \(scan.links.count) symlinked transcripts/folders followed · \(scan.broken.count) broken or unfollowed symlinks", "tarama: \(scan.files.count) yerel dosya · \(scan.stale.count) yarım kalmış geçici dosya · \(scan.links.count) kısayol döküm/klasör izlendi · \(scan.broken.count) kopuk ya da izlenmeyen kısayol"))
        scan.aliases.forEach { Log.write(say("symlinked project folder mapped to the home-folder name: \($0)", "kısayol proje klasörü ev klasörü adıyla eşlendi: \($0)")) }
        scan.links.forEach { Log.write(say("symlink followed: \($0)", "kısayol izlendi: \($0)")) }
        scan.broken.forEach { Log.write(say("broken or unfollowed symlink: \($0)", "kopuk ya da izlenmeyen kısayol: \($0)")) }
        if !options.dryRun {
            scan.stale.forEach { try? FileManager.default.removeItem(at: $0) }
        }
        let live = LiveSessions.read(paths.liveSessions)
        try stopper.check()
        enter(.planning)
        let records = RecordSync(paths: paths, layout: layout)
        let prep = try records.prepare(remote: remote.filter { layout.isRecord($0.key) }, git: git, index: index)
        owners = prep.owners
        conversations = prep.conversations
        let standing = records.standing(remote: remote, index: index, contents: prep.contents)
        if !standing.revived.isEmpty {
            for (path, entry) in index.files where entry.gone && !layout.isRecord(path) {
                if let session = layout.session(of: path), standing.revived.contains(session) { index.files[path] = nil }
            }
        }
        let purger = Purger(paths: paths, layout: layout)
        let marks = Purger.marks(remote)
        var requests = purger.requests()
        let fulfilled = requests.filter { request in request.ids.allSatisfy { (marks[request.scope] ?? []).contains($0) } }
        if !fulfilled.isEmpty && !options.dryRun {
            requests.removeAll { fulfilled.contains($0) }
            purger.save(requests)
        }
        var requestedDisk = Set<String>()
        var requestedAll = Set<String>()
        for request in requests {
            if request.scope == .disk { requestedDisk.formUnion(request.ids) } else { requestedAll.formUnion(request.ids) }
        }
        let purgedAll = (marks[.all] ?? []).union(requestedAll)
        let obsoleteDisk = (marks[.disk] ?? []).subtracting(requestedDisk).filter {
            !$0.hasPrefix("local_") && !standing.dormant.contains($0) && !purgedAll.contains($0)
        }
        let purgedDisk = (marks[.disk] ?? []).union(requestedDisk).subtracting(obsoleteDisk)
        let purgedTranscripts = purgedDisk.union(purgedAll).filter { !$0.hasPrefix("local_") }
        let purgedSessions = purgedAll.filter { $0.hasPrefix("local_") }
        let purgedPath = { (path: String) -> Bool in
            Purger.isMarker(path) || (self.layout.session(of: path).map(purgedTranscripts.contains) ?? false)
        }
        let recordSession = { (path: String) -> String? in
            if let identity = RecordSync.identity(path) { return "local_" + identity.session }
            if let record = RecordSync.marked(path), let identity = RecordSync.identity(record) { return "local_" + identity.session }
            if let session = OriginSync.session(of: path) { return session }
            return (PinSync.session(of: path) ?? SessionMarks.session(of: path)).map { "local_" + $0 }
        }
        let purgedRecord = { (path: String) -> Bool in recordSession(path).map(purgedSessions.contains) ?? false }
        let kept = try KeptHere(paths: paths).ids(local: scan.files, remote: remote, records: prep.contents, git: git)
        let keptPath = { (path: String) -> Bool in (self.layout.session(of: path) ?? recordSession(path)).map(kept.contains) ?? false }
        if !options.dryRun && (!purgedTranscripts.isEmpty || !purgedSessions.isEmpty) {
            let holder = RecordContext(claudeRunning: options.claudeRunning ?? ClaudeApp.isRunning, openAccount: AccountDirectory.openAccount(paths),
                                       blocked: [], localAhead: [], remoteAhead: [])
            let removed = purger.removeLocal(transcripts: purgedTranscripts, sessions: purgedSessions, live: live, context: holder)
            if removed.files + removed.records > 0 {
                Log.write(say("delete: \(removed.files) files or folders and \(removed.records) records moved to the Trash", "silme: \(removed.files) dosya ya da klasör ve \(removed.records) kayıt çöp sepetine taşındı"))
            }
            if removed.waiting > 0 {
                Log.write(say("delete: \(removed.waiting) records are waiting because Claude is signed in to that account", "silme: \(removed.waiting) kayıt Claude o hesapla açık olduğu için bekliyor"))
                report.removalsWaiting += removed.waiting
            }
            for path in Array(index.files.keys) where purgedPath(path) && !Purger.isMarker(path) {
                index.files[path] = nil
            }
        }
        let cutting = try Cutter(paths: paths, layout: layout).run(local: scan.files.filter { !purgedPath($0.key) && !keptPath($0.key) }, remote: remote, git: git, live: live,
                                                                   host: options.host, dryRun: options.dryRun, skip: kept)
        for (path, file) in cutting.files {
            scan.files[path] = file
            index.files[path] = nil
        }
        report.cuts += cutting.cut
        report.cutsWaiting = cutting.waiting
        report.problems += cutting.problems
        if cutting.cut + cutting.waiting + cutting.uploads.count > 0 {
            Log.write(say("rewound message: \(cutting.cut) transcripts cut on this Mac · \(cutting.waiting) transcripts waiting because the session is open · \(cutting.uploads.count) changes for GitHub", "geri sarılan mesaj: \(cutting.cut) döküm bu Mac'te kesildi · \(cutting.waiting) döküm oturum açık olduğu için bekliyor · GitHub'a \(cutting.uploads.count) değişiklik"))
        }
        let planner = Planner(layout: layout, forced: forced, halted: { [stopper] in stopper.isStopped })
        let left = { (path: String) -> Bool in purgedPath(path) || keptPath(path) || cutting.held.contains(path) }
        var plan = planner.plan(local: scan.files.filter { !left($0.key) },
                                remote: remote.filter { !layout.isRecord($0.key) && !left($0.key) }, index: index, live: live)
        plan.forgotten.removeAll(where: keptPath)
        if !kept.isEmpty { Log.write(say("kept on this Mac: \(kept.count) ids left out of the sync", "bu Mac'te kalan: \(kept.count) kimlik eşitlemeye alınmadı")) }
        try stopper.check()
        let planned = plan.downloads.count + plan.diverged.count
        let sleeping = Set((plan.downloads.map(\.path) + plan.diverged.map(\.path)).compactMap { layout.session(of: $0) }.filter { standing.dormant.contains($0) })
        if !standing.dormant.isEmpty {
            plan.downloads.removeAll { layout.session(of: $0.path).map(standing.dormant.contains) ?? false }
            plan.diverged.removeAll { layout.session(of: $0.path).map(standing.dormant.contains) ?? false }
        }
        explain(plan, remote: remote, skipped: planned - plan.downloads.count - plan.diverged.count)
        let repeated = Plan(downloads: plan.downloads.filter { attempted.contains($0.path) }, diverged: plan.diverged.filter { attempted.contains($0.path) })
        if !repeated.downloads.isEmpty || !repeated.diverged.isEmpty {
            Log.write(say("\(repeated.downloads.count + repeated.diverged.count) files already queued for download in this sync came up in the plan again; they won't be downloaded again now and will be compared from scratch in the next sync:", "bu eşitlemede zaten indirmeye alınmış \(repeated.downloads.count + repeated.diverged.count) dosya yeniden plana girdi; bu eşitlemede yeniden indirilmeyecek, sonraki eşitlemede baştan karşılaştırılacak:"))
            explain(repeated, remote: remote, skipped: 0)
            plan.downloads.removeAll { attempted.contains($0.path) }
            plan.diverged.removeAll { attempted.contains($0.path) }
            for path in Set(repeated.downloads.map(\.path) + repeated.diverged.map(\.path)) where index.files[path] != nil {
                index.files[path] = nil
            }
        }
        attempted.formUnion(plan.downloads.map(\.path))
        attempted.formUnion(plan.diverged.map(\.path))
        plan.forgotten.forEach { index.files[$0] = nil }
        plan.entries.forEach { index.files[$0.key] = $0.value }
        let tails = plan.diverged.reduce(Int64(0)) { $0 + Array($1.parts.dropFirst($1.matched)).totalLength }
        let incoming = shares(plan.downloads.map { ($0.path, $0.bytes) } + plan.diverged.map { ($0.path, Array($0.parts.dropFirst($0.matched)).totalLength) })
        let outgoing = shares(plan.uploads.map { ($0.path, $0.bytes) })
        update {
            $0.accounts = $0.accounts.mapValues { state in
                var settled = state
                settled.downloadTotal = state.downloadDone
                settled.uploadTotal = state.uploadDone
                return settled
            }
            for (account, bytes) in incoming { $0.accounts[account, default: AccountProgress()].downloadTotal += bytes }
            for (account, bytes) in outgoing { $0.accounts[account, default: AccountProgress()].uploadTotal += bytes }
            for (account, count) in tally(plan.downloads.map(\.path) + plan.diverged.map(\.path)) {
                let earlier = $0.accounts[account]?.downloadSessions ?? 0
                $0.accounts[account, default: AccountProgress()].downloadSessions = max(earlier, count)
            }
            for (account, count) in tally(plan.uploads.map(\.path)) {
                let earlier = $0.accounts[account]?.uploadSessions ?? 0
                $0.accounts[account, default: AccountProgress()].uploadSessions = max(earlier, count)
            }
            $0.downloadTotal = $0.downloadDone + plan.downloads.reduce(0) { $0 + $1.bytes } + tails
            $0.downloadSessions = max($0.downloadSessions, sessionCount(plan.downloads.map(\.path) + plan.diverged.map(\.path)))
            $0.uploadTotal = $0.uploadDone + plan.uploads.reduce(0) { $0 + $1.bytes }
            $0.uploadSessions = max($0.uploadSessions, sessionCount(plan.uploads.map(\.path)))
        }
        report.matchedFiles = plan.matched
        let (verdicts, lifted) = judge(plan, local: scan.files, remote: remote, git) { planner.sendableEnd($0, path: $1, live: live) }
        plan.uploads += lifted
        plan.live.removeAll { verdicts[$0] == .quiet || verdicts[$0] == .up }
        report.live = plan.live
        plan.unreadable.forEach { report.problems.append(say("\($0): couldn't be read", "\($0): okunamadı")) }
        if options.dryRun {
            report.uploadedFiles = plan.uploads.count
            report.uploadedBytes = plan.uploads.reduce(0) { $0 + $1.bytes }
            report.downloadedFiles = plan.downloads.count + plan.diverged.count
            report.downloadedBytes = plan.downloads.reduce(0) { $0 + $1.bytes } + tails
            index.commit = tip
            report.conflicts = plan.diverged.map(\.path)
            plan.uploads.forEach { note(&report, $0.path, sent: $0.bytes) }
            plan.downloads.forEach { note(&report, $0.path, received: $0.bytes) }
            preview = makePreview(plan, remote: remote, prep: prep, sleeping: sleeping, verdicts: verdicts, busy: LiveSessions.busy(paths.liveSessions),
                                  purged: purgedTranscripts, skip: purgedRecord, kept: keptPath)
            if var made = preview {
                let seen = OriginSync.firstHosts(remote)
                for (path, parts) in remote {
                    if let id = mainTranscript(path), let host = parts.last?.host { made.hosts[id] = host }
                }
                for record in made.listed.values {
                    guard let current = RecordRules.transcripts(record.object).first, made.hosts[current] == nil,
                          let session = record.object["sessionId"] as? String, let host = seen.records[session] else { continue }
                    made.hosts[current] = host
                }
                made.origins = previewOrigins(remote: remote, git: git, incoming: Array(made.incoming.values), seen: seen)
                preview = made
            }
            report.foldersMade = preview?.folders.count ?? 0
            return true
        }
        let trash = paths.trash.appendingPathComponent(FileOps.stamp(), isDirectory: true)
        var uploads = plan.uploads
        var downloads = plan.downloads
        var localAhead = Set(plan.uploads.compactMap { mainTranscript($0.path) })
        var remoteAhead = Set<String>()
        var failed = Set<String>()
        var again = false
        let forks = plan.diverged.filter { mainTranscript($0.path) != nil }
        for item in plan.diverged where mainTranscript(item.path) == nil {
            downloads.append(Download(path: item.path, target: item.file.url, mode: .rebase, seed: item.file.url, parts: item.parts, matched: item.matched, offset: item.offset, localSize: item.file.size, localMtime: item.file.mtime))
        }
        if !forks.isEmpty {
            let known = report.forks.count
            try resolve(forks, remote: remote, live: live, planner: planner, git: git, trash: trash, index: &index, report: &report, uploads: &uploads, localAhead: &localAhead, remoteAhead: &remoteAhead, failed: &failed)
            if report.forks.count > known { again = true }
        }
        try stopper.check()
        let indexFile = paths.indexFile
        try transfer(downloads, git, trash: trash, saved: { try index.save(indexFile) }) { item, entry, writer in
            if let entry {
                index.files[item.path] = entry
                report.downloadedFiles += 1
                report.downloadedBytes += item.bytes
                note(&report, item.path, received: item.bytes)
                if let session = mainTranscript(item.path) {
                    remoteAhead.insert(session)
                    report.hosts[session] = item.parts.last?.host
                    if cutting.ids.contains(session) { again = true }
                }
            } else if writer.diverged {
                failed.insert(item.path)
                forced.insert(item.path)
                attempted.remove(item.path)
                index.files[item.path] = nil
                again = true
            } else {
                failed.insert(item.path)
                report.problems.append("\(item.path): \(writer.failure ?? say("couldn't be written", "yazılamadı"))")
            }
        }
        try index.save(paths.indexFile)
        let blocked = Set((report.live + Array(failed)).compactMap { layout.session(of: $0) }).union(purgedTranscripts)
        let context = RecordContext(
            remoteTranscripts: Set(remote.keys.compactMap { mainTranscript($0) }),
            claudeRunning: options.claudeRunning ?? ClaudeApp.isRunning, openAccount: AccountDirectory.openAccount(paths),
            blocked: blocked, localAhead: localAhead, remoteAhead: remoteAhead, host: options.host)
        try stopper.check()
        enter(.records)
        let forkedBefore = report.recordsForked
        let keptEntries = index.files.filter { keptPath($0.key) }
        let keptShared = (index.shared ?? [:]).filter { kept.contains("local_" + $0.key) }
        let keptPins = (index.pins ?? [:]).filter { keptPath($0.key) }
        uploads += try records.run(remote: remote.filter { layout.isRecord($0.key) && !purgedRecord($0.key) && !keptPath($0.key) }, prep: prep, index: &index,
                                   report: &report, context: context, skip: purgedSessions.union(kept))
        index.files.merge(keptEntries) { $1 }
        index.shared?.merge(keptShared) { $1 }
        if report.recordsForked > forkedBefore { again = true }
        let pinning = PinSync(paths: paths, layout: layout).run(remote: remote, index: index, report: &report, context: context, skip: purgedSessions.union(kept))
        uploads += pinning.uploads
        var pinned = PinSync.states(remote)
        pinning.wanted.forEach { pinned[$0.key] = $0.value }
        let ordering = PinOrder(paths: paths, layout: layout).run(remote: remote, git: git, memory: index.pinOrder, pinned: pinned, activity: pinning.activity)
        uploads += ordering.uploads
        let settledOrder = ordering.memory.map { PinOrderMemory(shared: $0.shared, local: $0.local, oid: $0.oid) } ?? index.pinOrder
        if let made = ordering.memory {
            let earlier = index.pinOrder
            index.pinOrder = PinOrderMemory(shared: earlier?.shared ?? [], local: earlier?.local ?? made.local,
                                            oid: earlier?.oid, unsent: made.unsent)
        }
        uploads += try OriginSync(paths: paths, layout: layout).run(remote: remote.filter { !keptPath($0.key) }, git: git, host: options.host, skip: purgedSessions)
            .filter { !keptPath($0.path) }
        uploads += cutting.uploads
        uploads += try VersionSync(paths: paths, layout: layout).run(remote: remote, git: git, host: options.host)
        uploads += try HiddenAccounts(paths: paths).run(remote: remote, git: git, layout: layout)
        uploads += SessionMarks(paths: paths, layout: layout).run(remote: remote, host: options.host, skip: purgedSessions.union(kept))
        try holdSecrets(&uploads, except: Set(cutting.uploads.map(\.path)), &report)
        for request in requests {
            for id in request.ids where remote[Purger.markerPath(id, request.scope)] == nil {
                let data = Purger.content(request, id: id, host: options.host)
                uploads.append(Upload(path: Purger.markerPath(id, request.scope), file: nil, data: data, offset: 0, end: Int64(data.count), size: 0, mtime: 0))
            }
        }
        for id in obsoleteDisk {
            let path = Purger.markerPath(id, .disk)
            if let parts = remote[path] {
                Log.write(say("removing the delete mark (the session was reopened in an account): \(id)", "silme işareti kaldırılıyor (oturum bir hesapta yeniden açıldı): \(id)"))
                uploads.append(Upload(path: path, file: nil, data: nil, offset: 0, end: 0, removes: parts.map(\.name), size: 0, mtime: 0))
            }
        }
        if !purgedAll.isEmpty {
            let doomed = remote.filter { !Purger.isMarker($0.key) && (purgedRecord($0.key) || (layout.session(of: $0.key).map(purgedAll.contains) ?? false)) }
            if !doomed.isEmpty { Log.write(say("delete: removing \(doomed.count) files from the current state on GitHub", "silme: GitHub'ın son hâlinden \(doomed.count) dosya kaldırılıyor")) }
            for (path, parts) in doomed {
                uploads.append(Upload(path: path, file: nil, data: nil, offset: 0, end: 0, removes: parts.map(\.name), size: 0, mtime: 0))
            }
        }
        try index.save(paths.indexFile)
        if uploads.isEmpty {
            index.commit = tip
            index.pins = pinning.pins.merging(keptPins) { $1 }
            index.pinOrder = settledOrder
            return !again
        }
        try stopper.check()
        let pushed = try upload(uploads, base: tip, remote: remote, git, &index, &report)
        if pushed {
            index.pins = pinning.pins.merging(keptPins) { $1 }
            index.pinOrder = settledOrder
        }
        return pushed && !again
    }

    /// Drops everything about to be pushed for a session whose new content holds an access token the user hasn't allowed.
    private func holdSecrets(_ uploads: inout [Upload], except: Set<String>, _ report: inout SyncReport) throws {
        let records = RecordSync(paths: paths, layout: layout)
        let own = Array(records.loadParked().values) + Array(records.load().values)
        var talks: [String: Set<String>] = [:]
        for record in own {
            if let session = RecordSync.identity(record.path)?.session { talks[session, default: []].formUnion(RecordRules.transcripts(record.object)) }
        }
        let owners = { [layout, talks] (upload: Upload) -> [String] in
            guard !except.contains(upload.path) else { return [] }
            if let session = layout.session(of: upload.path) { return [session] }
            if let session = SessionMarks.session(of: upload.path) { return talks[session].map(Array.init) ?? ["local_" + session] }
            guard RecordSync.identity(upload.path) != nil, let object = upload.data.flatMap(RecordRules.decode) else { return [] }
            return RecordRules.transcripts(object)
        }
        let allowed = AllowedSecrets(paths: paths).marks()
        var held: [String: Set<Secrets.Finding>] = [:]
        var unread = Set<String>()
        for index in uploads.indices {
            let upload = uploads[index]
            let ids = owners(upload)
            guard !ids.isEmpty else { continue }
            try stopper.check()
            do {
                let found = try Secrets.find(&uploads[index], parts: jobs(for: [upload]).map { ($0.offset, $0.length) }).filter { !allowed.contains($0.mark) }
                if !found.isEmpty { ids.forEach { held[$0, default: []].formUnion(found) } }
            } catch {
                unread.insert(upload.path)
                report.problems.append(say("\(upload.path): changed while being read; it will be pushed in the next sync", "\(upload.path): okunurken değişti, sonraki eşitlemede gönderilecek"))
            }
        }
        guard !held.isEmpty || !unread.isEmpty else { return }
        // A session keeps every transcript it went through; none of them goes without the others.
        var stopped = Set(held.keys)
        var count = 0
        while count < stopped.count {
            count = stopped.count
            for record in own {
                let ids = RecordRules.transcripts(record.object)
                if !stopped.isDisjoint(with: ids) { stopped.formUnion(ids) }
            }
        }
        let before = uploads.reduce(Int64(0)) { $0 + $1.bytes }
        uploads.removeAll { unread.contains($0.path) || !stopped.isDisjoint(with: owners($0)) }
        let dropped = before - uploads.reduce(Int64(0)) { $0 + $1.bytes }
        update { $0.uploadTotal = max($0.uploadDone, $0.uploadTotal - dropped) }
        var titles: [String: String] = [:]
        var lead: [String: String] = [:]
        for record in own {
            let ids = RecordRules.transcripts(record.object)
            for id in ids {
                lead[id] = ids[0]
                titles[id] = record.object["title"] as? String
            }
        }
        for (session, ids) in Dictionary(grouping: held.keys, by: { lead[$0] ?? $0 }).sorted(by: { $0.key < $1.key }) {
            let found = ids.reduce(into: Set<Secrets.Finding>()) { $0.formUnion(held[$1] ?? []) }
            // The title itself may hold the token.
            let title = titles[session].flatMap { Secrets.find(Data($0.utf8)).isEmpty ? $0 : nil }
            let hold = SecretHold(session: session, title: title ?? String(session.prefix(8)), kinds: Set(found.map(\.kind)).sorted(), marks: found.map(\.mark).sorted())
            report.secrets.append(hold)
            Log.write(say("not pushed, holds an access token: \(session) · \(hold.kinds.joined(separator: ", "))", "gönderilmedi, içinde erişim anahtarı var: \(session) · \(hold.kinds.joined(separator: ", "))"))
        }
    }

    private func transfer(_ downloads: [Download], _ git: GitStore, trash: URL, saved: () throws -> Void = {},
                          each: (Download, IndexEntry?, DownloadWriter) -> Void) throws {
        var queue = downloads[...]
        while !queue.isEmpty {
            try stopper.check()
            let began = Date()
            var batch: [Download] = []
            var bytes: Int64 = 0
            while let next = queue.first, batch.isEmpty || bytes + next.bytes <= options.batchBytes {
                batch.append(next)
                bytes += next.bytes
                queue = queue.dropFirst()
            }
            statusLock.lock()
            let before = status.downloadDone
            statusLock.unlock()
            let weight = Double(bytes)
            let portion = shares(batch.map { ($0.path, $0.bytes) })
            let earlier = status.accounts.mapValues(\.downloadDone)
            enter(.downloading)
            try git.fetch(Array(Set(batch.flatMap { $0.wanted.map(\.oid) }))) { [weak self] line in
                guard let percent = SyncEngine.percent(line, "Receiving objects") else { return }
                self?.update {
                    $0.downloadDone = before + Int64(percent * weight)
                    $0.speed = SyncEngine.speed(line)
                    for (account, part) in portion {
                        $0.accounts[account, default: AccountProgress()].downloadDone = (earlier[account] ?? 0) + Int64(percent * Double(part))
                    }
                }
            }
            enter(.writing)
            update {
                $0.downloadDone = before + bytes
                for (account, part) in portion {
                    $0.accounts[account, default: AccountProgress()].downloadDone = (earlier[account] ?? 0) + part
                }
            }
            var order: [(position: Int, part: Part)] = []
            for (position, item) in batch.enumerated() {
                item.wanted.forEach { order.append((position, $0)) }
            }
            var writers: [Int: DownloadWriter] = [:]
            var cursor = 0
            try git.read(order.map(\.part.oid)) { _, content in
                let (position, part) = order[cursor]
                cursor += 1
                let item = batch[position]
                let writer = writers[position] ?? DownloadWriter(item)
                writers[position] = writer
                writer.accept(part, content)
                if writer.received == item.wanted.count {
                    writers[position] = nil
                    let entry = writer.finish(trash: trash)
                    if entry == nil { Log.write(say("couldn't be written: \(item.path) · \(writer.failure ?? "unknown reason")", "yazılamadı: \(item.path) · \(writer.failure ?? "bilinmeyen neden")")) }
                    each(item, entry, writer)
                }
            }
            git.clearScratch()
            try saved()
            Log.write(say("download batch: \(batch.count) files \(SyncEngine.megabytes(bytes)) · \(elapsed(began))", "indirme partisi: \(batch.count) dosya \(SyncEngine.megabytes(bytes)) · \(elapsed(began))"))
        }
    }

    private enum Verdict {
        case quiet, down, up, fork
    }

    private func judge(_ plan: Plan, local: [String: LocalFile], remote: RemoteTree, _ git: GitStore,
                       end: (LocalFile, String) -> Int64) -> (verdicts: [String: Verdict], lifted: [Upload]) {
        var verdicts: [String: Verdict] = [:]
        var lifted: [Upload] = []
        var open: [(path: String, file: LocalFile, parts: [Part], offset: Int64)] = []
        if options.dryRun {
            for item in plan.uploads {
                if Talk.isQuiet(item.path) {
                    verdicts[item.path] = .quiet
                } else if item.path.hasSuffix(".jsonl"), item.bytes <= Talk.probe, let file = item.file,
                          let tail = try? FileOps.read(file, offset: item.offset, length: item.bytes), Talk.keys(tail).isEmpty {
                    verdicts[item.path] = .quiet
                }
            }
            for item in plan.downloads {
                if Talk.isQuiet(item.path) {
                    verdicts[item.path] = .quiet
                } else if item.mode == .extend, item.path.hasSuffix(".jsonl"), let file = local[item.path] {
                    open.append((item.path, file, Array(item.wanted), item.offset))
                }
            }
            for item in plan.diverged where mainTranscript(item.path) != nil {
                open.append((item.path, item.file, Array(item.parts.dropFirst(item.matched)), item.offset))
            }
        }
        for path in plan.live where path.hasSuffix(".jsonl") {
            guard let file = local[path], let parts = remote[path] else { continue }
            switch Planner.relate(file, parts) {
            case .behind(let matched, let offset), .diverged(let matched, let offset):
                open.append((path, file, Array(parts.dropFirst(matched)), offset))
            default:
                verdicts[path] = .quiet
            }
        }
        let small = open.filter { $0.parts.totalLength <= Talk.peek }
        var contents: [String: Data] = [:]
        let wanted = Array(Set(small.flatMap { $0.parts.map(\.oid) }))
        if !wanted.isEmpty, (try? git.fetch(wanted)) != nil {
            try? git.read(wanted) { oid, data in contents[oid] = data }
        }
        let split = Set(plan.diverged.map(\.path))
        let held = Set(plan.live)
        for item in open {
            let length = item.file.size - item.offset
            let mine = length > Talk.probe ? nil : (try? FileOps.read(item.file.url, offset: item.offset, length: max(0, length))).map(Talk.keys)
            let tail = item.parts.reduce(Data?(Data())) { sum, part in
                guard let sum, let data = contents[part.oid] else { return nil }
                return sum + data
            }
            guard let theirs = tail.map(Talk.keys) else {
                if split.contains(item.path) { verdicts[item.path] = mine?.isEmpty == true ? .down : .fork }
                continue
            }
            let nothingThere = mine.map(theirs.isSubset) ?? theirs.isEmpty
            let nothingHere = mine?.isSubset(of: theirs) ?? false
            if held.contains(item.path), nothingThere, !nothingHere, let parts = remote[item.path] {
                verdicts[item.path] = .up
                lifted.append(Upload(path: item.path, file: item.file.url, data: nil, offset: item.offset, end: max(item.offset, end(item.file, item.path)),
                                     kept: Array(parts.dropLast(item.parts.count)), removes: item.parts.map(\.name), size: item.file.size, mtime: item.file.mtime))
            } else if nothingThere && (nothingHere || !split.contains(item.path)) {
                verdicts[item.path] = .quiet
            } else if split.contains(item.path) {
                verdicts[item.path] = nothingThere ? .up : nothingHere ? .down : .fork
            }
        }
        return (verdicts, lifted)
    }

    private func makePreview(_ plan: Plan, remote: RemoteTree, prep: RecordPrep, sleeping: Set<String>, verdicts: [String: Verdict], busy: Set<String>,
                             purged: Set<String>, skip: (String) -> Bool, kept: (String) -> Bool) -> SyncPreview {
        var preview = SyncPreview()
        let key = { (path: String) in self.layout.session(of: path) ?? path }
        for item in plan.uploads where verdicts[item.path] != .quiet {
            preview.flows[key(item.path), default: SessionFlow()].up += item.bytes
            if remote[item.path] == nil, mainTranscript(item.path) != nil { preview.flows[key(item.path), default: SessionFlow()].onlyHere = true }
            if busy.contains(key(item.path)) { preview.flows[key(item.path), default: SessionFlow()].busy = true }
        }
        for item in plan.downloads where verdicts[item.path] != .quiet {
            preview.flows[key(item.path), default: SessionFlow()].down += item.bytes
            if item.mode == .create, mainTranscript(item.path) != nil { preview.flows[key(item.path), default: SessionFlow()].onlyThere = true }
        }
        for item in plan.diverged where verdicts[item.path] != .quiet {
            let verdict = mainTranscript(item.path) == nil ? .down : verdicts[item.path] ?? .fork
            if verdict == .up {
                preview.flows[key(item.path), default: SessionFlow()].up += item.file.size - item.offset
            } else {
                preview.flows[key(item.path), default: SessionFlow()].down += Array(item.parts.dropFirst(item.matched)).totalLength
            }
            if verdict == .fork { preview.flows[key(item.path), default: SessionFlow()].fork = true }
        }
        plan.live.filter { verdicts[$0] != .quiet }.forEach { preview.flows[key($0), default: SessionFlow()].live = true }
        sleeping.forEach { preview.flows[$0, default: SessionFlow()].dormant = true }
        let records = RecordSync(paths: paths, layout: layout)
        let local = records.load()
        let parked = records.loadParked()
        let known = Set((Array(local.keys) + Array(parked.keys)).compactMap { RecordSync.identity($0)?.session })
        let transcripts = Scanner(paths: paths, layout: layout).transcripts().union(plan.downloads.compactMap { mainTranscript($0.path) })
        let stored = Set(remote.keys.compactMap { mainTranscript($0) })
        let turns = { (object: [String: Any]) in (object["completedTurns"] as? NSNumber)?.intValue }
        let own = { (session: String, object: [String: Any]) in
            RecordRules.transcripts(object).forEach { preview.owners[$0] = session }
        }
        for record in local.values {
            guard let identity = RecordSync.identity(record.path) else { continue }
            preview.turns[identity.session, default: SessionTurns()].here = SyncPreview.larger(preview.turns[identity.session]?.here, turns(record.object))
            own(identity.session, record.object)
        }
        for (path, _) in remote {
            guard let identity = RecordSync.identity(path) else { continue }
            var object: [String: Any]?
            if let data = prep.contents[path] {
                object = RecordRules.decode(data)
            } else if let record = local[path] {
                object = record.object
            }
            guard let object else { continue }
            preview.turns[identity.session, default: SessionTurns()].there = SyncPreview.larger(preview.turns[identity.session]?.there, turns(object))
            own(identity.session, object)
            guard local[path] == nil, !known.contains(identity.session), let data = prep.contents[path], let marker = RecordSync.marker(path),
                  remote[marker] == nil, let folder = records.folder(path),
                  let transcript = object["cliSessionId"] as? String, kept(path) || RecordSync.settled(transcript, here: transcripts, remote: stored), !purged.contains(transcript), !skip(path),
                  FileOps.info(folder.deletingLastPathComponent().path)?.isDirectory == true,
                  !FileManager.default.fileExists(atPath: folder.appendingPathComponent("deleted_\(identity.session)").path) else { continue }
            let record = LocalRecord(path: path, url: folder.appendingPathComponent("local_\(identity.session).json"), mtime: 0,
                                     object: RecordRules.localized(object, home: paths.home), portable: data, oid: "")
            if kept(path) { preview.kept[path] = record } else { preview.incoming[path] = record }
        }
        for plan in FolderMaker(paths: paths, layout: layout, host: options.host).plan(incoming: Array(preview.incoming.values)) {
            preview.folders.append(plan.path)
            plan.transcripts.forEach { preview.flows[$0, default: SessionFlow()].folder = true }
        }
        return preview
    }

    private func previewOrigins(remote: RemoteTree, git: GitStore, incoming: [LocalRecord],
                                seen: (transcripts: [String: String], records: [String: String])) -> [String: Origin] {
        let known = OriginSync(paths: paths, layout: layout).load()
        var sessions: [String: [String]] = [:]
        for record in incoming {
            guard let session = record.object["sessionId"] as? String else { continue }
            sessions[session, default: []] += RecordRules.transcripts(record.object)
        }
        var wanted: [String: [Part]] = [:]
        for session in sessions.keys where known[session] == nil {
            let path = OriginSync.path(session)
            if let parts = remote[path], parts.count == 1 { wanted[path] = parts }
        }
        var found: [String: Origin] = [:]
        if !wanted.isEmpty, let contents = try? RecordSync(paths: paths, layout: layout).fetchContents(wanted, git) {
            for (path, data) in contents {
                guard let session = OriginSync.session(of: path), let origin = try? JSONDecoder().decode(Origin.self, from: data) else { continue }
                found[session] = origin
            }
        }
        for (session, ids) in sessions where known[session] == nil && found[session] == nil {
            guard let host = OriginSync.guess(session, transcripts: ids, hosts: seen) else { continue }
            found[session] = Origin(account: nil, createdAt: nil, email: nil, home: nil, host: host)
        }
        return found
    }

    private func explain(_ plan: Plan, remote: RemoteTree, skipped: Int) {
        let created = plan.downloads.filter { $0.mode == .create }.count
        let extended = plan.downloads.filter { $0.mode == .extend }.count
        let rebased = plan.downloads.filter { $0.mode == .rebase }.count
        defer { if options.dryRun { Log.write(say("(check: per-session details not written)", "(bakış: oturum ayrıntısı yazılmadı)")) } }
        Log.write(say("plan: same \(plan.matched) · to pull \(plan.downloads.count) files \(SyncEngine.megabytes(plan.downloads.reduce(0) { $0 + $1.bytes })) (new \(created), append \(extended), replace \(rebased)) · diverged on both sides \(plan.diverged.count) · to push \(plan.uploads.count) files \(SyncEngine.megabytes(plan.uploads.reduce(0) { $0 + $1.bytes })) · waiting on open sessions \(plan.live.count) · not pulled because in no account \(skipped) · unreadable \(plan.unreadable.count)", "plan: aynı \(plan.matched) · inecek \(plan.downloads.count) dosya \(SyncEngine.megabytes(plan.downloads.reduce(0) { $0 + $1.bytes })) (yeni \(created), sonuna ekleme \(extended), yerine yazma \(rebased)) · iki tarafta ayrışan \(plan.diverged.count) · gidecek \(plan.uploads.count) dosya \(SyncEngine.megabytes(plan.uploads.reduce(0) { $0 + $1.bytes })) · açık oturum yüzünden bekleyen \(plan.live.count) · hiçbir hesapta açık olmadığı için inmeyen \(skipped) · okunamayan \(plan.unreadable.count)"))
        guard !options.dryRun else { return }
        var down: [String: (files: Int, bytes: Int64, kinds: Set<String>)] = [:]
        for item in plan.downloads {
            let key = layout.session(of: item.path) ?? item.path
            let kind = item.mode == .create ? say("not on this Mac", "bu Mac'te yok") : item.mode == .extend ? say("continues on GitHub", "GitHub'da devamı var") : say("to be replaced", "yerine yazılacak")
            down[key, default: (0, 0, [])].files += 1
            down[key, default: (0, 0, [])].bytes += item.bytes
            down[key, default: (0, 0, [])].kinds.insert(kind)
        }
        for item in plan.diverged {
            let key = layout.session(of: item.path) ?? item.path
            down[key, default: (0, 0, [])].files += 1
            down[key, default: (0, 0, [])].bytes += Array(item.parts.dropFirst(item.matched)).totalLength
            down[key, default: (0, 0, [])].kinds.insert(say("diverged on both sides", "iki tarafta ayrışmış"))
        }
        for (session, info) in down.sorted(by: { $0.value.bytes > $1.value.bytes }) {
            Log.write(say("to pull: \(session) · \(info.files) files · \(SyncEngine.megabytes(info.bytes)) · \(info.kinds.sorted().joined(separator: ", "))", "inecek: \(session) · \(info.files) dosya · \(SyncEngine.megabytes(info.bytes)) · \(info.kinds.sorted().joined(separator: ", "))"))
        }
        var up: [String: (files: Int, bytes: Int64, kinds: Set<String>)] = [:]
        for item in plan.uploads {
            let key = layout.session(of: item.path) ?? item.path
            let kind = remote[item.path] == nil ? say("not on GitHub", "GitHub'da yok") : item.removes.isEmpty ? say("continues on this Mac", "bu Mac'te devamı var") : say("changed in the middle on this Mac", "bu Mac'te ortasından değişmiş")
            up[key, default: (0, 0, [])].files += 1
            up[key, default: (0, 0, [])].bytes += item.bytes
            up[key, default: (0, 0, [])].kinds.insert(kind)
        }
        for (session, info) in up.sorted(by: { $0.value.bytes > $1.value.bytes }) {
            Log.write(say("to push: \(session) · \(info.files) files · \(SyncEngine.megabytes(info.bytes)) · \(info.kinds.sorted().joined(separator: ", "))", "gidecek: \(session) · \(info.files) dosya · \(SyncEngine.megabytes(info.bytes)) · \(info.kinds.sorted().joined(separator: ", "))"))
        }
    }

    private func resolve(
        _ items: [Diverged], remote: RemoteTree, live: Set<String>, planner: Planner, git: GitStore, trash: URL,
        index: inout LocalIndex, report: inout SyncReport, uploads: inout [Upload],
        localAhead: inout Set<String>, remoteAhead: inout Set<String>, failed: inout Set<String>
    ) throws {
        let forker = Forker(paths: paths, layout: layout)
        var staged: [String: URL] = [:]
        let staging = items.map { item -> Download in
            let folder = item.file.url.deletingLastPathComponent()
            let target = folder.appendingPathComponent("\(Layout.tempPrefix)uzak-\(item.file.url.lastPathComponent)")
            try? FileManager.default.removeItem(at: target)
            return Download(path: item.path, target: target, mode: .create, seed: item.file.url, parts: item.parts, matched: item.matched, offset: item.offset, localSize: item.file.size, localMtime: item.file.mtime)
        }
        try transfer(staging, git, trash: trash) { item, entry, writer in
            if entry != nil {
                staged[item.path] = item.target
            } else {
                failed.insert(item.path)
                report.conflicts.append(item.path)
                report.problems.append("\(item.path): \(writer.failure ?? say("the other version couldn't be downloaded", "öteki sürüm indirilemedi"))")
            }
        }
        for item in items {
            guard let incoming = staged[item.path], let session = mainTranscript(item.path) else { continue }
            let folder = (layout.localURL(item.path) ?? item.file.url).deletingLastPathComponent()
            let prefix = item.path.split(separator: "/").dropLast().joined(separator: "/")
            let common = Array(item.parts.prefix(item.matched))
            let remoteNewer = Forker.lastTimestamp(incoming) >= Forker.lastTimestamp(item.file.url)
            let fork = Forker.identifier("fork:\(session):\(remoteNewer ? "local" : "remote"):\(item.parts.last?.oid ?? ""):\(item.file.size)")
            let forkURL = folder.appendingPathComponent("\(fork).jsonl")
            let forkPath = "\(prefix)/\(fork).jsonl"
            do {
                guard FileOps.info(item.file.url.path).map({ $0.size == item.file.size && $0.mtime == item.file.mtime }) == true else {
                    throw Failure(say("changed during the sync", "eşitleme sırasında değişti"))
                }
                let mine = try Talk.keys(item.file.url, from: item.offset)
                let theirs = try Talk.keys(incoming, from: item.offset)
                if mine.isSubset(of: theirs) {
                    let tail = Array(item.parts.dropFirst(item.matched)).totalLength
                    try FileOps.moveAside(item.file.url, into: trash, relative: item.path)
                    try FileOps.moveOver(incoming, to: item.file.url)
                    if let info = FileOps.info(item.file.url.path) {
                        index.files[item.path] = IndexEntry(size: info.size, mtime: info.mtime, parts: item.parts.tokens, gone: false)
                    }
                    index.setFollow(session, true)
                    remoteAhead.insert(session)
                    localAhead.remove(session)
                    report.downloadedFiles += 1
                    report.downloadedBytes += tail
                    note(&report, item.path, received: tail)
                    report.hosts[session] = item.parts.last?.host
                    Log.write(say("no fork created: \(session) · the local difference has no message missing on GitHub; took GitHub's version", "çatal açılmadı: \(session) · buradaki farkta GitHub'da olmayan mesaj yok, GitHub'daki alındı"))
                    continue
                }
                if theirs.isSubset(of: mine) {
                    try? FileManager.default.removeItem(at: incoming)
                    let end = planner.sendableEnd(item.file, path: item.path, live: live)
                    uploads.append(Upload(path: item.path, file: item.file.url, data: nil, offset: item.offset, end: max(end, item.offset), kept: common, removes: item.parts.dropFirst(item.matched).map(\.name), size: item.file.size, mtime: item.file.mtime))
                    localAhead.insert(session)
                    Log.write(say("no fork created: \(session) · GitHub's difference has no message missing here; pushing the local version", "çatal açılmadı: \(session) · GitHub'daki farkta burada olmayan mesaj yok, buradaki gönderiliyor"))
                    continue
                }
                var name: String
                uploads.removeAll { $0.path == forkPath }
                if remoteNewer {
                    forker.cloneOnce(item.file.url, to: forkURL)
                    guard FileOps.info(forkURL.path)?.size == item.file.size else { throw Failure(say("the fork file couldn't be written", "çatal dosyası yazılamadı")) }
                    try FileOps.moveOver(incoming, to: item.file.url)
                    forker.cloneOnce(folder.appendingPathComponent(session, isDirectory: true), to: folder.appendingPathComponent(fork, isDirectory: true))
                    forker.cloneOnce(paths.fileHistory.appendingPathComponent(session, isDirectory: true), to: paths.fileHistory.appendingPathComponent(fork, isDirectory: true))
                    name = try forker.writeRecords(session: session, fork: fork, host: options.host, incoming: [:])
                    if let info = FileOps.info(item.file.url.path) {
                        index.files[item.path] = IndexEntry(size: info.size, mtime: info.mtime, parts: item.parts.tokens, gone: false)
                    }
                    if let info = FileOps.info(forkURL.path) {
                        uploads.append(Upload(path: forkPath, file: forkURL, data: nil, offset: item.offset, end: info.size, links: common, size: info.size, mtime: info.mtime))
                    }
                    index.setFollow(session, true)
                    remoteAhead.insert(session)
                    localAhead.remove(session)
                    let tail = Array(item.parts.dropFirst(item.matched)).totalLength
                    report.downloadedFiles += 1
                    report.downloadedBytes += tail
                    note(&report, item.path, received: tail)
                } else {
                    if !FileOps.moveExclusive(incoming, to: forkURL) {
                        try? FileManager.default.removeItem(at: incoming)
                    }
                    guard FileOps.info(forkURL.path)?.size == item.parts.totalLength else { throw Failure(say("the fork file couldn't be written", "çatal dosyası yazılamadı")) }
                    let origin = item.parts.last?.host ?? say("other Mac", "öteki Mac")
                    let contents = try forker.remoteRecords(session: session, remote: remote, git: git)
                    name = try forker.writeRecords(session: session, fork: fork, host: origin, incoming: contents)
                    let tail = Array(item.parts.dropFirst(item.matched)).totalLength
                    report.downloadedFiles += 1
                    report.downloadedBytes += tail
                    note(&report, forkPath, received: tail)
                    if let info = FileOps.info(forkURL.path) {
                        let total = item.parts.totalLength
                        uploads.append(Upload(path: forkPath, file: nil, data: nil, offset: total, end: total, links: item.parts, size: info.size, mtime: info.mtime))
                    }
                    let end = planner.sendableEnd(item.file, path: item.path, live: live)
                    uploads.append(Upload(path: item.path, file: item.file.url, data: nil, offset: item.offset, end: max(end, item.offset), kept: common, removes: item.parts.dropFirst(item.matched).map(\.name), size: item.file.size, mtime: item.file.mtime))
                    localAhead.insert(session)
                }
                if name.isEmpty { name = say("\(session.prefix(8)) fork", "\(session.prefix(8)) çatalı") }
                if heldHere(session) {
                    report.needsRestart = true
                    report.recordsAppeared += 1
                }
                report.forks.append(ForkNote(session: session, fork: fork, name: name, keptLocal: !remoteNewer))
            } catch {
                try? FileManager.default.removeItem(at: incoming)
                failed.insert(item.path)
                report.conflicts.append(item.path)
                report.problems.append(say("\(item.path): couldn't be forked (\(error.localizedDescription))", "\(item.path): çatallanamadı (\(error.localizedDescription))"))
                Log.write(say("couldn't fork: \(item.path) · \(Log.describe(error))", "çatallanamadı: \(item.path) · \(Log.describe(error))"))
            }
        }
    }

    private struct Job {
        var upload: Int
        var sequence: Int
        var offset: Int64
        var length: Int64
    }

    private func jobs(for uploads: [Upload]) -> [Job] {
        var jobs: [Job] = []
        for (position, upload) in uploads.enumerated() where !upload.isBare {
            var offset = upload.offset
            var sequence = upload.kept.count + upload.links.count
            if upload.end == upload.offset {
                if sequence == 0 {
                    jobs.append(Job(upload: position, sequence: 0, offset: offset, length: 0))
                }
                continue
            }
            while offset < upload.end {
                let length = min(options.partSize, upload.end - offset)
                jobs.append(Job(upload: position, sequence: sequence, offset: offset, length: length))
                offset += length
                sequence += 1
            }
        }
        return jobs
    }

    static var layout: String {
        say("""
            README.md
            projects/
              _home/                                  your home folder (~)
                <session>.jsonl/                      one conversation = one folder
                  000000-16777216-<Mac name>          first 16 MB
                  000001-16777216-<Mac name>          next 16 MB
                  000002-734003-<Mac name>            the part added later
                <session>/                            that conversation's side files
                  subagents/agent-….jsonl/000000-…
                  custom-title.json/000000-…
              _home-Projects-example/                 ~/Projects/example
              -Volumes-Disk/                          folders outside home, as they are
            file-history/<session>/<file>@v1/000000-… rewind points
            desktop/<account>/<org>/local_<session>.json/000000-…    the session's record in that account's list
            desktop/<account>/<org>/removed_<session>.json/000000-…  "removed from this account" mark
            desktop/origins/local_<session>.json/000000-…            the account and Mac the session started on
            """, """
            README.md
            projects/
              _home/                                  ev klasörünüz (~)
                <oturum>.jsonl/                       bir konuşma = bir klasör
                  000000-16777216-<Mac adı>           ilk 16 MB
                  000001-16777216-<Mac adı>           sonraki 16 MB
                  000002-734003-<Mac adı>             sonradan eklenen kısım
                <oturum>/                             o konuşmanın yan dosyaları
                  subagents/agent-….jsonl/000000-…
                  custom-title.json/000000-…
              _home-Projects-ornek/                   ~/Projects/ornek
              -Volumes-Disk/                          ev dışındaki klasörler aynen
            file-history/<oturum>/<dosya>@v1/000000-… geri alma noktaları
            desktop/<hesap>/<kuruluş>/local_<oturum>.json/000000-…    o hesabın listesindeki oturum kaydı
            desktop/<hesap>/<kuruluş>/removed_<oturum>.json/000000-…  "bu hesaptan çıkarıldı" işareti
            desktop/origins/local_<oturum>.json/000000-…              oturumun ilk açıldığı hesap ve Mac
            """)
    }

    static var readme: String {
        say("""
            # Claude sessions

            \(GitHub.marker); don't edit it by hand.

            ## Layout

            ```
            \(layout)
            ```

            - Every file is a folder named after it; its parts, joined in order, give back the file itself:
              `cat "<file>"/* > restored.jsonl`
            - Part name: sequence number, byte count, the Mac that added the part. Parts aren't compressed and never pass 16 MB.
            - An existing part never changes. As a conversation grows, only the new part is added as a new piece.
            - `_home` is each Mac's own home folder; paths in records are written with `${HOME}`.
            - `desktop/` is Claude Desktop's per-account session list; it holds no account-private fields.
            - When a session is removed from an account its record isn't deleted; a `removed_…` mark is placed next to it. When the mark goes away the session comes back to that account.

            """, """
            # Claude konuşmaları

            \(GitHub.marker); elle değiştirmeyin.

            ## Düzen

            ```
            \(layout)
            ```

            - Her dosya kendi adını taşıyan bir klasördür; içindeki parçalar sırayla uç uca eklenince dosyanın kendisi çıkar:
              `cat "<dosya>"/* > geri.jsonl`
            - Parça adı: sıra numarası, bayt sayısı, parçayı ekleyen Mac. Parçalar sıkıştırılmaz, 16 MB'ı geçmez.
            - Var olan parça değişmez. Konuşma uzadıkça yalnız yeni kısım yeni parça olarak eklenir.
            - `_home` her Mac'te o Mac'in ev klasörüdür; kayıtlardaki yollar `${HOME}` ile yazılır.
            - `desktop/` Claude Desktop'ın hesap başına oturum listesidir; hesaba özel alanlar bulunmaz.
            - Bir oturum bir hesaptan çıkarılınca kaydı silinmez; yanına `removed_…` işareti konur. İşaret kalkınca oturum o hesaba geri gelir.

            """)
    }

    func installTemplate() throws {
        try FileOps.ensureDirectory(paths.state)
        let lock = try FileLock(paths.lockFile, wait: 15)
        defer { lock.release() }
        if let address = settings.address, !address.isLocal { try Elsewhere.requirePrivate(address) }
        let git = try GitStore(paths: paths, remote: settings.remoteURL, host: options.host)
        try git.prepare()
        _ = try ensureTemplate(git, try git.fetchTip(), known: nil)
        git.clearScratch()
    }

    private func upload(_ uploads: [Upload], base: String?, remote: RemoteTree, _ git: GitStore, _ index: inout LocalIndex, _ report: inout SyncReport) throws -> Bool {
        var tip = base
        var queue = uploads[...]
        statusLock.lock()
        let start = status.uploadDone
        statusLock.unlock()
        var done: Int64 = 0
        update { $0.uploadTotal = max($0.uploadTotal, start + uploads.reduce(0) { $0 + $1.bytes }) }
        while !queue.isEmpty {
            try stopper.check()
            let began = Date()
            var batch: [Upload] = []
            var bytes: Int64 = 0
            while let next = queue.first, batch.isEmpty || bytes + next.bytes <= options.batchBytes {
                batch.append(next)
                bytes += next.bytes
                queue = queue.dropFirst()
            }
            let before = done
            let weight = Double(bytes)
            let pending = jobs(for: batch)
            let portion = shares(batch.map { ($0.path, $0.bytes) })
            let earlier = status.accounts.mapValues(\.uploadDone)
            enter(.preparing)
            var added: [[(sequence: Int, part: Part)]] = Array(repeating: [], count: batch.count)
            var failed = Set<Int>()
            var adds: [(path: String, oid: String)] = []
            var removes: [String] = []
            let importer = try git.importer()
            do {
                if tip == nil {
                    let text = Data(SyncEngine.readme.utf8)
                    try importer.add(text)
                    adds.append((path: "README.md", oid: GitHash.blob(text)))
                }
                var cursor = 0
                while cursor < pending.count {
                    var window: [Job] = []
                    var load: Int64 = 0
                    while cursor < pending.count, window.isEmpty || (window.count < 16 && load < 256 * 1024 * 1024) {
                        window.append(pending[cursor])
                        load += pending[cursor].length
                        cursor += 1
                    }
                    var loaded = [Data?](repeating: nil, count: window.count)
                    var oids = [String](repeating: "", count: window.count)
                    let guardLock = NSLock()
                    DispatchQueue.concurrentPerform(iterations: window.count) { slot in
                        let job = window[slot]
                        let source = batch[job.upload]
                        var content: Data?
                        if let data = source.data {
                            content = data.subdata(in: Int(job.offset)..<Int(job.offset + job.length))
                        } else if let file = source.file {
                            content = try? FileOps.read(file, offset: job.offset, length: job.length)
                        }
                        let oid = content.map(GitHash.blob) ?? ""
                        if let searched = source.searched[job.offset], searched != oid { content = nil }
                        guardLock.lock()
                        loaded[slot] = content
                        oids[slot] = oid
                        guardLock.unlock()
                    }
                    for (slot, job) in window.enumerated() where !failed.contains(job.upload) {
                        guard let content = loaded[slot] else {
                            failed.insert(job.upload)
                            continue
                        }
                        try importer.add(content)
                        let name = Part.name(sequence: job.sequence, length: job.length, host: options.host)
                        added[job.upload].append((job.sequence, Part(name: name, length: job.length, oid: oids[slot])))
                    }
                }
                try importer.finish()
            } catch {
                importer.abandon()
                git.clearScratch()
                throw error
            }
            var final: [Int: [Part]] = [:]
            for (position, item) in batch.enumerated() {
                if failed.contains(position) {
                    report.problems.append(say("\(item.path): changed while being read; it will be pushed in the next sync", "\(item.path): okunurken değişti, sonraki eşitlemede gönderilecek"))
                    continue
                }
                removes += item.removes.map { "\(item.path)/\($0)" }
                if item.isBare { continue }
                var linked: [Part] = []
                for (offset, part) in item.links.enumerated() {
                    let name = Part.name(sequence: item.kept.count + offset, length: part.length, host: part.host ?? options.host)
                    linked.append(Part(name: name, length: part.length, oid: part.oid))
                }
                let fresh = added[position].map(\.part)
                for part in linked + fresh {
                    adds.append((path: "\(item.path)/\(part.name)", oid: part.oid))
                }
                final[position] = item.kept + linked + fresh
            }
            let sentCount = batch.count - failed.count
            if sentCount == 0 {
                git.clearScratch()
                done += bytes
                continue
            }
            let commit = try git.commit(base: tip, adds: adds, removes: removes, message: "\(options.host): \(sentCount) files, \(SyncEngine.megabytes(bytes))")
            enter(.pushing)
            let outcome = try git.push(commit) { [weak self] line in
                guard let percent = SyncEngine.percent(line, "Writing objects") else { return }
                self?.update {
                    $0.uploadDone = start + before + Int64(percent * weight)
                    $0.speed = SyncEngine.speed(line)
                    for (account, part) in portion {
                        $0.accounts[account, default: AccountProgress()].uploadDone = (earlier[account] ?? 0) + Int64(percent * Double(part))
                    }
                }
            }
            git.clearScratch()
            Log.write(say("push: \(sentCount) files \(SyncEngine.megabytes(bytes)) · \(outcome == .accepted ? "accepted by GitHub" : "rejected by GitHub (another Mac pushed first), reading again") · \(elapsed(began))", "gönderim: \(sentCount) dosya \(SyncEngine.megabytes(bytes)) · \(outcome == .accepted ? "GitHub kabul etti" : "GitHub reddetti (öteki Mac önce göndermiş), yeniden okunacak") · \(elapsed(began))"))
            if outcome == .rejected {
                return false
            }
            report.pushes += 1
            for (position, item) in batch.enumerated() where !failed.contains(position) {
                guard let parts = final[position] else {
                    index.files[item.path] = nil
                    if RecordSync.marked(item.path) != nil { report.removalsCleared += 1 }
                    continue
                }
                if SessionMarks.owns(item.path) {
                    report.marksSent += 1
                    continue
                }
                if VersionSync.owns(item.path) || HiddenAccounts.owns(item.path) || item.path.hasPrefix(Cutter.root) { continue }
                index.files[item.path] = IndexEntry(size: item.size, mtime: item.mtime, parts: parts.tokens, gone: false, archived: item.archived)
                if OriginSync.session(of: item.path) != nil {
                    report.originsSent += 1
                } else if item.path == PinOrder.path {
                    report.pinOrderSent = true
                } else if PinSync.session(of: item.path) != nil {
                    report.pinsSent += 1
                } else if RecordSync.marked(item.path) != nil {
                    report.removalsSent += 1
                } else if layout.isRecord(item.path) {
                    report.recordsSent += 1
                    if let identity = RecordSync.identity(item.path) {
                        report.accounts[identity.account, default: AccountActivity()].uploaded += 1
                    }
                } else {
                    report.uploadedFiles += 1
                    report.uploadedBytes += item.bytes
                    note(&report, item.path, sent: item.bytes)
                    if let session = mainTranscript(item.path) {
                        report.hosts[session] = options.host
                    }
                }
            }
            done += bytes
            update {
                $0.uploadDone = start + done
                for (account, part) in portion {
                    $0.accounts[account, default: AccountProgress()].uploadDone = (earlier[account] ?? 0) + part
                }
            }
            try index.save(paths.indexFile)
            let fresh = try git.fetchTip()
            if fresh != commit {
                return false
            }
            tip = fresh
        }
        index.commit = tip
        return true
    }

    private func summarize(_ report: inout SyncReport) {
        var titles: [String: String] = [:]
        var folders: [String: String] = [:]
        var owners: [String: Set<String>] = [:]
        var lead: [String: String] = [:]
        for record in RecordSync(paths: paths, layout: layout).load().values {
            let progress = RecordProgress(record.object)
            let account = RecordSync.identity(record.path)?.account
            let ids = [progress.current].compactMap({ $0 }) + progress.prior
            for transcript in ids {
                if let title = progress.title, !title.isEmpty { titles[transcript] = title }
                if let folder = record.object["cwd"] as? String { folders[transcript] = folder }
                if let account { owners[transcript, default: []].insert(account) }
                if lead[transcript] == nil, let first = ids.first { lead[transcript] = first }
            }
        }
        var seen = Set<String>()
        report.problems = report.problems.filter { seen.insert($0).inserted }
        for account in Array(report.accounts.keys) {
            report.accounts[account]?.sent = 0
            report.accounts[account]?.received = 0
            report.accounts[account]?.sentBytes = 0
            report.accounts[account]?.receivedBytes = 0
        }
        var states: [String: String] = [:]
        for path in report.live {
            if let session = layout.session(of: path) { states[session] = "live" }
        }
        for path in report.conflicts {
            if let session = layout.session(of: path) { states[session] = "conflict" }
        }
        for fork in report.forks {
            states[fork.session] = "forked"
        }
        var sessions = Set(states.keys)
        for (session, bytes) in report.sent where bytes > 0 {
            sessions.insert(session)
        }
        for (session, bytes) in report.received where bytes > 0 {
            sessions.insert(session)
        }
        var grouped: [String: [String]] = [:]
        for session in sessions {
            grouped[lead[session] ?? session, default: []].append(session)
        }
        let rank = ["conflict": 3, "forked": 2, "live": 1]
        var changes: [SessionChange] = []
        for (key, members) in grouped {
            let sent: Int64 = members.reduce(0) { $0 + (report.sent[$1] ?? 0) }
            let received: Int64 = members.reduce(0) { $0 + (report.received[$1] ?? 0) }
            let state = members.compactMap { states[$0] }.max { (rank[$0] ?? 0) < (rank[$1] ?? 0) } ?? "ok"
            let known = report.folders
            let hosts = report.hosts
            let folder: String = members.compactMap { folders[$0] ?? known[$0] }.first ?? ""
            let title = titles[key] ?? members.compactMap { titles[$0] }.first
            let host = hosts[key] ?? members.compactMap { hosts[$0] }.first
            changes.append(SessionChange(id: key, title: title, folder: folder, sent: sent, received: received, state: state, host: host))
            let accounts = members.reduce(into: Set<String>()) { $0.formUnion(owners[$1] ?? []) }
            for account in accounts.isEmpty ? [""] : accounts {
                if sent > 0 {
                    report.accounts[account, default: AccountActivity()].sent += 1
                    report.accounts[account, default: AccountActivity()].sentBytes += sent
                }
                if received > 0 {
                    report.accounts[account, default: AccountActivity()].received += 1
                    report.accounts[account, default: AccountActivity()].receivedBytes += received
                }
            }
        }
        report.sessions = changes.sorted { first, second in
            let (a, b) = (first.sent + first.received, second.sent + second.received)
            return a == b ? first.id < second.id : a > b
        }
    }
}
