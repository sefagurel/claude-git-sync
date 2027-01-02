import Foundation

struct RewindCut: Codable, Equatable {
    var id: String
    var keep: Int64
    var messages: [String]
    var until: String
    var title: String
    var by: String?
    var at: Int64?

    func joined(_ other: RewindCut) -> RewindCut {
        var cut = keep <= other.keep ? self : other
        cut.messages = Set(messages).union(other.messages).sorted()
        cut.until = max(until, other.until)
        return cut
    }
}

struct Rewind: Identifiable {
    enum State {
        case ready, pending, nothing, missing, continued
    }

    var id: String
    var transcript: String
    var at: Int64
    var state: State
    var keep: Int64 = 0
    var bytes: Int64 = 0
    var prompts = 0
    var messages: [String] = []
    var until = ""
    var text = ""
    var elsewhere = false

    static func edges(_ records: [[String: Any]]) -> [(id: String, parent: String, child: String, point: String, at: Int64)] {
        var found: [String: (id: String, parent: String, child: String, point: String, at: Int64)] = [:]
        for record in records {
            for case let edge as [String: Any] in record["rewindEdges"] as? [Any] ?? [] {
                guard let parent = edge["parent"] as? String, let point = edge["forkPoint"] as? String, Layout.isSessionID(parent[...]) else { continue }
                let child = edge["child"] as? String ?? ""
                let id = edge["id"] as? String ?? "\(parent)-\(child)"
                found[id] = (id, parent, child, point, (edge["at"] as? NSNumber)?.int64Value ?? 0)
            }
        }
        return found.values.sorted { ($0.at, $0.id) > ($1.at, $1.id) }
    }

    static func lines(_ data: Data) -> [(offset: Int, bytes: Data)] {
        var found: [(Int, Data)] = []
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 10) ?? data.endIndex
            if end > start { found.append((start - data.startIndex, Data(data[start..<end]))) }
            start = end < data.endIndex ? data.index(after: end) : end
        }
        return found
    }

    static func prompt(_ object: [String: Any]) -> String? {
        guard object["type"] as? String == "user", object["isMeta"] as? Bool != true, object["isCompactSummary"] as? Bool != true,
              let message = object["message"] as? [String: Any] else { return nil }
        if let text = message["content"] as? String { return text }
        guard let blocks = (message["content"] as? [Any])?.compactMap({ $0 as? [String: Any] }),
              !blocks.contains(where: { $0["type"] as? String == "tool_result" }) else { return nil }
        let text = blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        return text.hasPrefix("[Request interrupted") ? nil : text
    }

    private static func holds(_ data: Data, _ text: String) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.count >= 4, let quoted = try? JSONSerialization.data(withJSONObject: words, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else { return false }
        return data.range(of: quoted.dropFirst().dropLast()) != nil
    }

    static func load(_ records: [[String: Any]], paths: AppPaths, layout: Layout) -> [Rewind] {
        let files = OriginSync(paths: paths, layout: layout).files()
        let waiting = Cutter(paths: paths, layout: layout).requests()
        var contents: [String: Data] = [:]
        let read = { (id: String) -> Data? in
            if let data = contents[id] { return data }
            guard let url = files[id], let data = try? Data(contentsOf: layout.follow(url) ?? url, options: .alwaysMapped) else { return nil }
            contents[id] = data
            return data
        }
        return edges(records).map { edge in
            var rewind = Rewind(id: edge.id, transcript: edge.parent, at: edge.at, state: .missing)
            guard let data = read(edge.parent) else { return rewind }
            rewind.state = .nothing
            guard let point = data.range(of: Data("\"uuid\":\"\(edge.point)\"".utf8), options: .backwards),
                  let end = data[point.upperBound...].firstIndex(of: 10) else { return rewind }
            let base = data.index(after: end)
            let tail = lines(data[base...]).map { (offset: $0.offset, object: RecordRules.decode($0.bytes) ?? [:]) }
            guard var first = tail.firstIndex(where: { prompt($0.object) != nil }) else { return rewind }
            rewind.text = prompt(tail[first].object) ?? ""
            while first > 0, tail[first - 1].object["type"] as? String == "queue-operation" || tail[first - 1].object["isMeta"] as? Bool == true { first -= 1 }
            let written = rewind.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let answered = tail[..<first].lastIndex { $0.object["type"] as? String == "assistant" || $0.object["type"] as? String == "user" }.map { $0 + 1 } ?? 0
            if !written.isEmpty, let queued = tail[answered..<first].firstIndex(where: {
                ($0.object["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == written
            }) { first = queued }
            let doomed = tail[first...]
            rewind.keep = Int64(base - data.startIndex + tail[first].offset)
            rewind.bytes = Int64(data.count) - rewind.keep
            rewind.messages = doomed.compactMap { $0.object["uuid"] as? String }
            rewind.until = doomed.compactMap { $0.object["timestamp"] as? String }.max() ?? ""
            let prompts = doomed.filter { prompt($0.object) != nil }
            rewind.prompts = prompts.count
            let limit = RewindTime.text(edge.at)
            let later = edge.at > 0 && prompts.contains { ($0.object["timestamp"] as? String).map { $0 > limit } ?? false }
            rewind.state = later ? .continued : waiting.contains { $0.id == edge.parent && $0.keep <= rewind.keep } ? .pending : .ready
            rewind.elsewhere = holds(data[data.startIndex..<data.index(data.startIndex, offsetBy: Int(rewind.keep))], rewind.text)
                || (read(edge.child).map { holds($0, rewind.text) } ?? false)
            return rewind
        }
    }

    func cut(title: String) -> RewindCut {
        RewindCut(id: transcript, keep: keep, messages: messages, until: until, title: title)
    }
}

enum RewindTime {
    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    static func text(_ milliseconds: Int64) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1000))
    }
}

struct Cutter {
    static let root = "\(Purger.root)/cut/"

    enum Tail {
        case clean, doomed, grown
    }

    struct Outcome {
        var files: [String: LocalFile] = [:]
        var held = Set<String>()
        var uploads: [Upload] = []
        var ids = Set<String>()
        var cut = 0
        var waiting = 0
        var problems: [String] = []
    }

    let paths: AppPaths
    let layout: Layout

    var requestsFile: URL { paths.state.appendingPathComponent("cut-requests.json") }

    func requests() -> [RewindCut] {
        guard let data = try? Data(contentsOf: requestsFile) else { return [] }
        return (try? JSONDecoder().decode([RewindCut].self, from: data)) ?? []
    }

    func save(_ requests: [RewindCut]) {
        try? FileOps.ensureDirectory(paths.state)
        if requests.isEmpty {
            try? FileManager.default.removeItem(at: requestsFile)
        } else {
            try? JSONEncoder().encode(requests).write(to: requestsFile, options: .atomic)
        }
    }

    func add(_ cut: RewindCut) {
        save(requests() + [cut])
    }

    static func inspect(_ url: URL, size: Int64, _ cut: RewindCut) -> Tail {
        guard size > cut.keep, let data = try? FileOps.read(url, offset: cut.keep, length: size - cut.keep) else { return .clean }
        let objects = Rewind.lines(data).compactMap { RecordRules.decode($0.bytes) }
        let ids = objects.compactMap { $0["uuid"] as? String }
        let known = Set(cut.messages)
        guard let first = ids.first else {
            let queued = objects.filter { $0["type"] as? String == "queue-operation" }.compactMap { $0["timestamp"] as? String }
            return queued.contains { $0 <= cut.until } ? .doomed : .clean
        }
        guard known.contains(first) else { return .clean }
        return ids.allSatisfy(known.contains) ? .doomed : .grown
    }

    static func shorten(_ file: LocalFile, to keep: Int64) throws -> LocalFile {
        guard let now = FileOps.info(file.url.path), now.size == file.size, now.mtime == file.mtime else {
            throw Failure(say("\(file.url.lastPathComponent) changed during the sync", "\(file.url.lastPathComponent) eşitleme sırasında değişti"))
        }
        let handle = try FileHandle(forWritingTo: file.url)
        try handle.truncate(atOffset: UInt64(keep))
        try handle.close()
        guard let info = FileOps.info(file.url.path), info.size == keep else { throw Failure(say("\(file.url.lastPathComponent) couldn't be cut", "\(file.url.lastPathComponent) kesilemedi")) }
        return LocalFile(url: file.url, size: info.size, mtime: info.mtime)
    }

    func cleanTrash(_ cuts: [RewindCut]) {
        let byID = Dictionary(uniqueKeysWithValues: cuts.map { ("\($0.id).jsonl", $0) })
        guard !byID.isEmpty, let walker = FileManager.default.enumerator(at: paths.trash, includingPropertiesForKeys: nil) else { return }
        while let url = walker.nextObject() as? URL {
            guard let cut = byID[url.lastPathComponent], let info = FileOps.info(url.path), info.isRegular,
                  Cutter.inspect(url, size: info.size, cut) == .doomed else { continue }
            _ = try? Cutter.shorten(LocalFile(url: url, size: info.size, mtime: info.mtime), to: cut.keep)
        }
    }

    func run(local: [String: LocalFile], remote: RemoteTree, git: GitStore, live: Set<String>, host: String, dryRun: Bool, skip: Set<String> = []) throws -> Outcome {
        var outcome = Outcome()
        var marked: [String: RewindCut] = [:]
        for data in try SmallFiles(paths: paths, layout: layout).read(Cutter.root, remote: remote, git: git, keep: !dryRun).values {
            if let cut = try? JSONDecoder().decode(RewindCut.self, from: data), !skip.contains(cut.id) { marked[cut.id] = cut }
        }
        let (asked, later) = (requests().filter { !skip.contains($0.id) }, requests().filter { skip.contains($0.id) })
        var cuts = marked
        for cut in asked { cuts[cut.id] = cuts[cut.id].map { $0.joined(cut) } ?? cut }
        outcome.ids = Set(cuts.keys)
        guard !cuts.isEmpty else { return outcome }
        var refused = Set<String>()
        for (path, file) in local {
            guard let id = Layout.mainTranscript(path), let cut = cuts[id] else { continue }
            let tail = Cutter.inspect(file.url, size: file.size, cut)
            if tail == .clean { continue }
            if tail == .grown {
                refused.insert(id)
                outcome.problems.append(say("“\(cut.title)”: the conversation continued after the rewound part; the message wasn't deleted", "“\(cut.title)”: geri sarılan bölümden sonra bu konuşma sürmüş; mesaj silinmedi"))
                continue
            }
            let parts = remote[path] ?? []
            var stored: Int64 = 0
            switch parts.isEmpty ? Relation.ahead(0) : Planner.relate(file, parts) {
            case .identical: stored = file.size
            case .ahead(let offset): stored = offset
            default: continue
            }
            if dryRun {
                outcome.held.insert(path)
                continue
            }
            var now = file
            if live.contains(id) {
                outcome.waiting += 1
                outcome.held.insert(path)
            } else {
                now = try Cutter.shorten(file, to: cut.keep)
                outcome.files[path] = now
                outcome.cut += 1
            }
            if stored > cut.keep {
                var kept: [Part] = []
                var offset: Int64 = 0
                for part in parts {
                    guard offset + part.length <= cut.keep else { break }
                    kept.append(part)
                    offset += part.length
                }
                outcome.held.insert(path)
                outcome.uploads.append(Upload(path: path, file: now.url, data: nil, offset: offset, end: cut.keep, kept: kept,
                                              removes: parts.dropFirst(kept.count).map(\.name), size: now.size, mtime: now.mtime))
            }
        }
        guard !dryRun else { return outcome }
        cleanTrash(cuts.values.filter { !refused.contains($0.id) })
        for id in Set(asked.map(\.id)).sorted() where !refused.contains(id) {
            guard var cut = cuts[id], marked[id].map({ $0.keep != cut.keep || Set($0.messages) != Set(cut.messages) }) ?? true else { continue }
            cut.by = host
            cut.at = Int64(Date().timeIntervalSince1970 * 1000)
            let data = try JSONEncoder().encode(cut)
            let path = Cutter.root + id
            outcome.uploads.append(Upload(path: path, file: nil, data: data, offset: 0, end: Int64(data.count),
                                          removes: (remote[path] ?? []).map(\.name), size: 0, mtime: 0))
        }
        let left = asked.filter { cut in
            guard !refused.contains(cut.id) else { return false }
            return marked[cut.id].map { $0.keep > cut.keep || !Set($0.messages).isSuperset(of: cut.messages) } ?? true
        }
        if left != asked { save(left + later) }
        return outcome
    }
}
