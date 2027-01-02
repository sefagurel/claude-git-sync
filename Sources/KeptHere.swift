import Foundation

/// Sessions and folders the user keeps on this Mac only: they are neither pushed nor pulled.
/// A mark is a transcript id, a `local_…` session id or an absolute folder path.
struct KeptHere {
    let paths: AppPaths
    let layout: Layout

    private var file: URL { paths.state.appendingPathComponent("kept-here.json") }

    init(paths: AppPaths) {
        self.paths = paths
        layout = Layout(paths: paths)
    }

    // An unreadable list stops the sync: treating it as empty would push what the user asked to keep here.
    func marks() throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        do {
            return try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: file))
        } catch {
            throw Failure(say("The list of sessions kept on this Mac couldn't be read: \(file.path)", "Bu Mac'te kalan oturumların listesi okunamadı: \(file.path)"))
        }
    }

    func set(_ names: Set<String>, kept: Bool) throws {
        try FileOps.ensureDirectory(paths.state)
        // A running sync has already read the list; it would push what is being marked now.
        let lock = try FileLock(paths.lockFile, wait: 2)
        defer { lock.release() }
        let marks = try kept ? marks().union(names) : marks().subtracting(names)
        try JSONEncoder().encode(marks.sorted()).write(to: file, options: .atomic)
    }

    static func names(_ row: SessionRow) -> Set<String> {
        row.transcripts.union(row.sessions)
    }

    /// The marked folder that holds `path`; the home folder only stands for itself, not for everything under it.
    func folder(of path: String, _ marks: Set<String>) -> String? {
        marks.first { $0.hasPrefix("/") && (path == $0 || ($0 != paths.home && path.hasPrefix($0 + "/"))) }
    }

    func attach(_ rows: inout [SessionRow], _ marks: Set<String>) {
        var kept = Set<String>()
        for index in rows.indices {
            let row = rows[index]
            guard !marks.isDisjoint(with: KeptHere.names(row)) || folder(of: row.folder, marks) != nil || row.parent.map(kept.contains) ?? false else { continue }
            rows[index].keptHere = true
            kept.insert(row.id)
        }
    }

    /// Every transcript and session id the sync must leave alone, including ones created here or on another Mac after the mark was set.
    func ids(local: [String: LocalFile], remote: RemoteTree, records: [String: Data], git: GitStore) throws -> Set<String> {
        var marks = try marks()
        guard !marks.isEmpty else { return [] }
        let incoming = records.reduce(into: [String: LocalRecord]()) { found, item in
            guard let object = RecordRules.decode(item.value) else { return }
            found[item.key] = LocalRecord(path: item.key, url: paths.records, mtime: 0, object: RecordRules.localized(object, home: paths.home), portable: item.value, oid: "")
        }
        var rows = Assigner(paths: paths, adopts: false).rows(incoming: incoming)
        marks.formUnion(try inFolders(marks, local: local, remote: remote, listed: rows.reduce(into: []) { $0.formUnion($1.transcripts) }, git: git))
        attach(&rows, marks)
        for row in rows where row.keptHere { marks.formUnion(KeptHere.names(row)) }
        for record in incoming.values {
            let names = Set(RecordRules.transcripts(record.object) + [record.object["sessionId"] as? String].compactMap { $0 })
            if !marks.isDisjoint(with: names) { marks.formUnion(names) }
        }
        return marks.filter { !$0.hasPrefix("/") }
    }

    /// Transcripts in the marked folders. Project names lose their slashes, so "a-b" may be "a/b" or a neighbour of "a"; the transcript itself says which.
    private func inFolders(_ marks: Set<String>, local: [String: LocalFile], remote: RemoteTree, listed: Set<String>, git: GitStore) throws -> Set<String> {
        let folders = marks.filter { $0.hasPrefix("/") }
        guard !folders.isEmpty else { return [] }
        let keys = Set(folders.map { layout.canonicalKey(Layout.encode($0)) })
        let above = folders.filter { $0 != paths.home }.map { layout.canonicalKey(Layout.encode($0)) + "-" }
        var places: [String: (key: String, main: String?)] = [:]
        for path in Set(local.keys).union(remote.keys) {
            let pieces = path.split(separator: "/")
            guard pieces.count > 2, pieces[0] == "projects", let id = layout.session(of: path), !marks.contains(id) else { continue }
            let key = String(pieces[1])
            guard keys.contains(key) || above.contains(where: key.hasPrefix) else { continue }
            if Layout.mainTranscript(path) != nil { places[id] = (key, path) } else if places[id] == nil { places[id] = (key, nil) }
        }
        let file = paths.state.appendingPathComponent("kept-folders.json")
        let stored = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        var known = stored.filter { places[$0.key] != nil }
        // Sessions with a record are placed by it; only the terminal's have to be asked, once each.
        let unseen = places.compactMap { id, place in
            place.main.flatMap { path in local[path] == nil && known[id] == nil && !listed.contains(id) ? remote[path]?.first.map { (id: id, path: path, part: $0) } : nil }
        }
        for start in stride(from: 0, to: unseen.count, by: 8) {
            let batch = unseen[start..<min(start + 8, unseen.count)]
            let heads = try RecordSync(paths: paths, layout: layout).fetchContents(Dictionary(uniqueKeysWithValues: batch.map { ($0.path, [$0.part]) }), git)
            for item in batch { known[item.id] = heads[item.path].flatMap(FolderMaker.firstFolder) ?? "" }
        }
        if known != stored { try? JSONEncoder().encode(known).write(to: file, options: .atomic) }
        return Set(places.compactMap { id, place in
            let told = place.main.flatMap { local[$0] }.flatMap { FolderMaker.firstFolder($0.url) } ?? known[id]
            if let real = told.map({ FolderMaker.terminalFolder($0, home: paths.home) ?? $0 }), layout.canonicalKey(Layout.encode(real)) == place.key {
                return folder(of: real, marks) == nil ? nil : id
            }
            return listed.contains(id) ? nil : id
        })
    }
}
