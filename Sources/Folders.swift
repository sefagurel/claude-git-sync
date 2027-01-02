import Foundation

struct FolderPlan: Equatable {
    var path: String
    var transcripts: [String]
}

struct FolderMaker {
    let paths: AppPaths
    let layout: Layout
    let host: String

    struct Memory: Codable, Equatable {
        var handled: Set<String> = []
        var terminal: [String: String] = [:]
        var held: Set<String> = []
    }

    var file: URL { paths.state.appendingPathComponent("folders.json") }

    func memory() -> Memory {
        guard let data = try? Data(contentsOf: file) else { return Memory() }
        return (try? JSONDecoder().decode(Memory.self, from: data)) ?? Memory()
    }

    static func terminalFolder(_ path: String, home: String) -> String? {
        let root = (home as NSString).deletingLastPathComponent
        guard root.count > 1, path.hasPrefix(root + "/") else { return nil }
        let rest = path.dropFirst(root.count + 1)
        let name = String(rest.prefix { $0 != "/" })
        guard !name.isEmpty, name != "Shared", root + "/" + name != home else { return nil }
        return home + rest.dropFirst(name.count)
    }

    static func firstFolder(_ url: URL) -> String? {
        guard let size = FileOps.info(url.path)?.size, size > 0,
              let head = try? FileOps.read(url, offset: 0, length: min(size, 256 << 10)) else { return nil }
        return firstFolder(head)
    }

    static func firstFolder(_ data: Data) -> String? {
        let head = data.prefix(256 << 10)
        let needle = Data("\"cwd\"".utf8)
        for line in head.split(separator: 10) where line.range(of: needle) != nil {
            if let object = RecordRules.decode(Data(line)), let cwd = object["cwd"] as? String, cwd.hasPrefix("/") { return cwd }
        }
        return OriginSync.value("cwd", in: head).flatMap { $0.hasPrefix("/") ? $0 : nil }
    }

    private func elsewhere(_ origin: Origin) -> Bool {
        if let source = origin.host { return source != host }
        if let home = origin.home { return home != paths.home }
        return false
    }

    static func insideRepository(_ path: String) -> Bool {
        guard let range = path.range(of: "/.claude/worktrees/") else { return false }
        return FileManager.default.fileExists(atPath: String(path[..<range.lowerBound]))
    }

    private func collect(_ memory: inout Memory, incoming: [LocalRecord]) -> (plans: [FolderPlan], held: [String]) {
        let origins = OriginSync(paths: paths, layout: layout).load()
        let records = RecordSync(paths: paths, layout: layout)
        let active = Array(records.load().values)
        let parked = Array(records.loadParked().values)
        var desktop = Set<String>()
        for record in active + parked + incoming {
            desktop.formUnion(RecordRules.transcripts(record.object))
        }
        var wanted: [String: Set<String>] = [:]
        for (record, arriving) in active.map({ ($0, false) }) + incoming.map({ ($0, true) }) {
            let origin = (record.object["sessionId"] as? String).flatMap { origins[$0]?.origin }
            guard origin.map({ elsewhere($0) }) ?? arriving else { continue }
            for key in ["cwd", "originCwd"] {
                guard let path = record.object[key] as? String, path.hasPrefix("/") else { continue }
                wanted[path, default: []].formUnion(RecordRules.transcripts(record.object))
            }
        }
        for (id, url) in OriginSync(paths: paths, layout: layout).files() where !desktop.contains(id) {
            if memory.terminal[id] == nil, let found = FolderMaker.firstFolder(layout.follow(url) ?? url) {
                memory.terminal[id] = found
            }
            guard let cwd = memory.terminal[id], let target = FolderMaker.terminalFolder(cwd, home: paths.home) else { continue }
            wanted[target, default: []].insert(id)
        }
        var plans: [FolderPlan] = []
        var held: [String] = []
        for (raw, ids) in wanted.sorted(by: { $0.key < $1.key }) {
            let path = raw.count > 1 && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
            guard !memory.handled.contains(path) else { continue }
            if FileManager.default.fileExists(atPath: path) {
                memory.handled.insert(path)
                continue
            }
            if FolderMaker.insideRepository(path) {
                held.append(path)
                continue
            }
            plans.append(FolderPlan(path: path, transcripts: ids.sorted()))
        }
        return (plans, held)
    }

    func plan(incoming: [LocalRecord]) -> [FolderPlan] {
        var memory = memory()
        return collect(&memory, incoming: incoming).plans
    }

    @discardableResult
    func make() -> (made: [String], failed: [String]) {
        let before = memory()
        var memory = before
        var made: [String] = []
        var failed: [String] = []
        let found = collect(&memory, incoming: [])
        for path in found.held where !memory.held.contains(path) {
            memory.held.insert(path)
            Log.write(say("folder not created: \(path) · worktree folder; its repository is on this Mac, so an empty folder would sit inside it and the session would run in the main repository", "klasör açılmadı: \(path) · worktree klasörü; deposu bu Mac'te var, boş klasör deponun içinde kalır ve oturum ana depoda çalışırdı"))
        }
        for plan in found.plans {
            memory.handled.insert(plan.path)
            do {
                try FileManager.default.createDirectory(atPath: plan.path, withIntermediateDirectories: true)
                made.append(plan.path)
                Log.write(say("folder created: \(plan.path) · \(plan.transcripts.count) transcripts", "klasör açıldı: \(plan.path) · \(plan.transcripts.count) döküm"))
            } catch {
                failed.append(plan.path)
                Log.write(say("couldn't create folder: \(plan.path) · \(Log.describe(error))", "klasör açılamadı: \(plan.path) · \(Log.describe(error))"))
            }
        }
        if memory != before {
            try? FileOps.ensureDirectory(paths.state)
            try? JSONEncoder().encode(memory).write(to: file, options: .atomic)
        }
        return (made, failed)
    }
}
