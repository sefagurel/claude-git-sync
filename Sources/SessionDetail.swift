import AppKit
import SwiftUI

struct SessionCopy: Identifiable {
    enum Place {
        case open, parked, coming
    }

    var account: String
    var organization: String
    var place: Place
    var object: [String: Any]

    var session: String { object["sessionId"] as? String ?? "" }
    var id: String { "\(account)/\(organization)/\(session)" }

    func text(_ key: String) -> String? {
        (object[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    func number(_ key: String) -> Int64? {
        FieldText.isFlag(object[key]) ? nil : (object[key] as? NSNumber)?.int64Value
    }

    func flag(_ key: String) -> Bool {
        object[key] as? Bool == true
    }

    func list(_ key: String) -> [[String: Any]] {
        (object[key] as? [Any])?.compactMap { $0 as? [String: Any] } ?? []
    }

    func words(_ key: String) -> [String] {
        (object[key] as? [Any])?.compactMap { $0 as? String } ?? []
    }
}

struct SessionFile: Identifiable {
    var id: String
    var size: Int64?
    var current: Bool
    var stored: Int64?
    var parts = 0
    var extras = 0
    var extraBytes: Int64 = 0
    var backups = 0
    var backupBytes: Int64 = 0
}

struct SessionKin: Identifiable {
    var id: String
    var title: String
    var fork = false

    static func sources(_ object: [String: Any]) -> [SessionKin] {
        let spawned = (object["spawnedFrom"] as? [String: Any])?["sessionId"] as? String
        let forked = object["forkedFromSessionId"] as? String
        return [spawned.map { SessionKin(id: $0, title: "") }, forked == spawned ? nil : forked.map { SessionKin(id: $0, title: "", fork: true) }].compactMap { $0 }
    }
}

struct SessionDetail {
    var copies: [SessionCopy] = []
    var sprung: [SessionKin] = []
    var files: [SessionFile] = []
    var pinPlace: Int?
    var rewinds: [Rewind] = []
    var context: ContextUse?

    var lead: SessionCopy? {
        copies.max { first, second in
            let rank = { (copy: SessionCopy) in (copy.place == .open ? 2 : copy.place == .parked ? 1 : 0, copy.number("lastActivityAt") ?? 0) }
            return rank(first) < rank(second)
        }
    }

    static func load(_ row: SessionRow, paths: AppPaths, incoming: [LocalRecord]) -> SessionDetail {
        var detail = SessionDetail()
        var sprung: [String: SessionKin] = [:]
        for (root, place) in [(paths.records, SessionCopy.Place.open), (paths.parked, SessionCopy.Place.parked)] {
            for account in FileOps.names(in: root).sorted() where Layout.isSessionID(account[...]) {
                let folder = root.appendingPathComponent(account, isDirectory: true)
                for organization in FileOps.names(in: folder).sorted() where Layout.isSessionID(organization[...]) {
                    let home = folder.appendingPathComponent(organization, isDirectory: true)
                    for name in FileOps.names(in: home).sorted() where name.hasSuffix(".json") {
                        let session = String(name.dropLast(5))
                        guard let data = try? Data(contentsOf: home.appendingPathComponent(name)), let object = RecordRules.decode(data) else { continue }
                        if row.sessions.contains(session) {
                            detail.copies.append(SessionCopy(account: account, organization: organization, place: place, object: object))
                        } else if let source = SessionKin.sources(object).first(where: { row.sessions.contains($0.id) }) {
                            sprung[session] = SessionKin(id: session, title: object["title"] as? String ?? sprung[session]?.title ?? "", fork: source.fork)
                        }
                    }
                }
            }
        }
        detail.sprung = sprung.values.sorted { ($0.title, $0.id) < ($1.title, $1.id) }
        let known = Set(detail.copies.map(\.id))
        for record in incoming.sorted(by: { $0.path < $1.path }) {
            guard let identity = RecordSync.identity(record.path), row.sessions.contains("local_" + identity.session) else { continue }
            let copy = SessionCopy(account: identity.account, organization: identity.organization, place: .coming, object: record.object)
            if !known.contains(copy.id) { detail.copies.append(copy) }
        }
        let hidden = HiddenAccounts(paths: paths).ids()
        let shown = detail.copies.filter { !hidden.contains($0.account) }
        if !shown.isEmpty { detail.copies = shown }
        var ordered: [String] = []
        for copy in detail.copies.sorted(by: { ($0.number("lastActivityAt") ?? 0) > ($1.number("lastActivityAt") ?? 0) }) {
            for id in RecordRules.transcripts(copy.object) where !ordered.contains(id) { ordered.append(id) }
        }
        for id in row.transcripts.sorted() where !ordered.contains(id) { ordered.append(id) }
        let current = Set(detail.copies.compactMap { $0.text("cliSessionId") })
        let folders = FileOps.names(in: paths.projects)
        let index = LocalIndex.load(paths.indexFile, remote: Settings(remote: paths.remote).remoteURL)
        let weigh = { (folder: URL) -> (count: Int, bytes: Int64) in
            var count = 0
            var bytes: Int64 = 0
            let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
            while let url = walker?.nextObject() as? URL {
                guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else { continue }
                count += 1
                bytes += Int64(values.fileSize ?? 0)
            }
            return (count, bytes)
        }
        detail.files = ordered.map { id in
            let home = folders.first { FileOps.info(paths.projects.appendingPathComponent($0, isDirectory: true).appendingPathComponent("\(id).jsonl").path) != nil }
            var file = SessionFile(id: id, size: nil, current: current.contains(id))
            if let home {
                let folder = paths.projects.appendingPathComponent(home, isDirectory: true)
                file.size = FileOps.info(folder.appendingPathComponent("\(id).jsonl").path)?.size
                (file.extras, file.extraBytes) = weigh(folder.appendingPathComponent(id, isDirectory: true))
            }
            (file.backups, file.backupBytes) = weigh(paths.fileHistory.appendingPathComponent(id, isDirectory: true))
            for (path, entry) in index.files where !entry.gone && path.hasSuffix("/\(id).jsonl") {
                file.stored = (file.stored ?? 0) + entry.parts.reduce(0) { $0 + Part.tokenLength($1) }
                file.parts += entry.parts.count
            }
            return file
        }
        let config = paths.records.deletingLastPathComponent().appendingPathComponent("claude_desktop_config.json")
        if let data = try? Data(contentsOf: config), let object = RecordRules.decode(data),
           let stored = (object["preferences"] as? [String: Any])?["epitaxyPrefs"] as? [String: Any] {
            let order = PinOrder.sessions(((stored["dframe-local-slice"] as? [String: Any])?["pinnedOrder"] as? [Any])?.compactMap { $0 as? String } ?? [])
            detail.pinPlace = row.sessions.compactMap { order.firstIndex(of: String($0.dropFirst(6))) }.min().map { $0 + 1 }
        }
        if let id = detail.lead?.text("cliSessionId"), let url = OriginSync(paths: paths, layout: Layout(paths: paths)).files()[id] {
            detail.context = ContextUse.read(Layout(paths: paths).follow(url) ?? url)
        }
        detail.rewinds = Rewind.load(detail.copies.map(\.object), paths: paths, layout: Layout(paths: paths))
        return detail
    }
}

enum FieldText {
    static func isFlag(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func plain(_ value: Any, pretty: Bool = false) -> String {
        if value is NSNull { return "null" }
        if isFlag(value) { return (value as? Bool) == true ? "true" : "false" }
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        guard JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value, options: options) else { return "\(value)" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

struct SessionDetailPage: View {
    @ObservedObject var model: AppModel
    @Binding var page: Page
    let row: SessionRow
    var sync: String?

    @State private var detail = SessionDetail()
    @State private var asking: Rewind?
    @State private var shown: Set<String> = []

    private static let labelWidth: CGFloat = 150

    private func leave() {
        if asking == nil { model.openedSession = nil } else { asking = nil }
    }

    var body: some View {
        WindowFrame(title: row.title, subtitle: row.folder.isEmpty ? say("Session details", "Oturum ayrıntıları") : (row.folder as NSString).abbreviatingWithTildeInPath, back: leave) {
            EmptyView()
        } content: {
            PageColumn(width: 900) {
                heading
                general
                marks
                if !detail.rewinds.isEmpty { rewinds }
                if !detail.copies.isEmpty { accounts }
            }
        }
        .background {
            Button(say("Back", "Geri"), action: leave)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .overlay { cutLayer }
        .onAppear { load() }
        .onChange(of: row) { _, _ in load() }
        .onChange(of: model.isSyncing) { _, syncing in if !syncing { load() } }
        .onChange(of: page) { _, _ in model.openedSession = nil }
    }

    private func load() {
        let row = row
        let paths = model.paths
        let incoming = Array((model.preview?.listed ?? [:]).values)
        DispatchQueue.global(qos: .userInitiated).async {
            let made = SessionDetail.load(row, paths: paths, incoming: incoming)
            DispatchQueue.main.async {
                guard self.row.id == row.id else { return }
                detail = made
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(row.title).font(.system(size: 20, weight: .semibold)).lineLimit(3).textSelection(.enabled)
            HStack(spacing: 6) {
                if row.pinned {
                    Tag(text: row.pinnedFromParent ? say("Pinned via parent", "Üstüyle pinli") : say("Pinned", "Pinli"), symbol: "pin.fill",
                        tint: row.pinnedFromParent ? Palette.muted : Palette.accentInk, fill: row.pinnedFromParent ? Palette.fillDeep : Palette.accentSoft)
                }
                if row.archived { Tag(text: say("Archived", "Arşivli"), symbol: "archivebox", tint: Palette.amber, fill: Palette.amberSoft) }
                if row.fork { Tag(text: say("Fork", "Çatal"), symbol: "arrow.triangle.branch", tint: Palette.muted, fill: Palette.fillDeep) }
                if row.on.isEmpty && row.coming.isEmpty { Tag(text: say("Deleted from all accounts", "Her hesaptan silinmiş"), symbol: "trash", tint: Palette.red, fill: Palette.redSoft) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
    }

    private func fact<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(Palette.muted).frame(width: Self.labelWidth, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func fact(_ label: String, _ text: String?, mono: Bool = false) -> some View {
        if let text, !text.isEmpty {
            fact(label) {
                Text(text).font(mono ? .mono : .row).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }

    private func when(_ milliseconds: Int64?) -> String? {
        guard let milliseconds, milliseconds > 0 else { return nil }
        return Texts.moment(Date(timeIntervalSince1970: Double(milliseconds) / 1000))
    }

    private func mac(_ host: String?) -> String? {
        guard let host, !host.isEmpty else { return nil }
        return host == GitStore.hostName ? say("this Mac (\(host))", "bu Mac (\(host))") : host
    }

    @ViewBuilder
    private func kin(_ kin: SessionKin) -> some View {
        if let target = model.rows.first(where: { $0.sessions.contains(kin.id) }) {
            jump(target)
        } else {
            Text([kin.title.isEmpty ? String(kin.id.suffix(8)) : kin.title, say("not in the lists on this Mac", "bu Mac'teki listelerde yok")].joined(separator: " · "))
                .foregroundStyle(Palette.muted).lineLimit(1)
        }
    }

    private func jump(_ target: SessionRow) -> some View {
        Button {
            model.openedSession = target.id
        } label: {
            Text(target.title).lineLimit(1)
        }
        .buttonStyle(.quiet(Palette.accentInk))
        .font(.row)
        .help(say("Open this session's details", "Bu oturumun ayrıntılarını aç"))
    }

    private var general: some View {
        let lead = detail.lead
        let children = model.rows.filter { $0.parent == row.id }
        let above = row.parent.flatMap { id in model.rows.first { $0.id == id } }
        let earlier = Dictionary(detail.copies.flatMap { SessionKin.sources($0.object) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values
            .filter { !(above?.sessions.contains($0.id) ?? false) && !row.sessions.contains($0.id) }.sorted { $0.id < $1.id }
        let left = detail.sprung.filter { kin in !children.contains { $0.sessions.contains(kin.id) } }
        let origin = [row.originAccount.map { model.title(of: $0) } ?? row.originEmail, mac(row.originHost)].compactMap { $0 }.joined(separator: " · ")
        let sizes = [row.size.map { Texts.size($0) }, row.turns.map { Texts.messages($0) }].compactMap { $0 }
        let change = model.report?.sessions.first { row.transcripts.contains($0.id) }
        let last = [change.flatMap { $0.sent > 0 ? say("\(Texts.size($0.sent)) pushed", "\(Texts.size($0.sent)) gitti") : nil },
                    change.flatMap { $0.received > 0 ? say("\(Texts.size($0.received)) pulled", "\(Texts.size($0.received)) indi") : nil }].compactMap { $0 }
        let state = sync ?? (model.preview == nil ? (model.checking ? say("Checking…", "Kontrol ediliyor…") : say("Not checked yet · press Check on the Sessions page", "Henüz kontrol edilmedi · Oturumlar sayfasında Kontrol et'e basın")) : say("In sync with GitHub", "GitHub'la aynı"))
        return Block(title: say("General", "Genel"), rowHeight: 30) {
            fact(say("Folder", "Klasör")) {
                HStack(spacing: 6) {
                    Text(row.folder.isEmpty ? say("unknown", "bilinmiyor") : (row.folder as NSString).abbreviatingWithTildeInPath).textSelection(.enabled)
                    if row.folderMissing { Tag(text: say("missing on this Mac", "bu Mac'te yok"), symbol: "folder.badge.questionmark", tint: Palette.amber, fill: Palette.amberSoft) }
                }
            }
            if let first = lead?.text("originCwd"), first != row.folder {
                fact(say("Original folder", "İlk klasör"), (first as NSString).abbreviatingWithTildeInPath)
            }
            fact(say("Created", "Oluşturulma"), when(row.created ?? lead?.number("createdAt")))
            fact(say("Created in", "İlk açıldığı yer"), origin)
            fact(say("Last active", "Son etkinlik"), [when(row.lastActivity), mac(row.host).map { say("last used on \($0)", "son devam eden: \($0)") }].compactMap { $0 }.joined(separator: " · "))
            fact(say("Size", "Boyut"), sizes.joined(separator: " · "))
            if let context = detail.context { fact(say("Context usage", "Context doluluğu")) { fill(context) } }
            fact(say("Sync", "Eşitleme"), state)
            if !last.isEmpty { fact(say("In the last sync", "Son eşitlemede"), last.joined(separator: " · ")) }
            if let parent = row.parent {
                fact(row.fork ? say("Forked from", "Çatallandığı oturum") : say("Parent session", "Üst oturum")) {
                    if let target = model.rows.first(where: { $0.id == parent }) {
                        jump(target)
                    } else {
                        Text(say("not in the lists on this Mac", "bu Mac'teki listelerde yok")).foregroundStyle(Palette.muted)
                    }
                }
            }
            ForEach(earlier) { source in
                fact(source.fork ? say("Forked from", "Çatallandığı oturum") : say("Former parent", "Eski üst oturum")) { kin(source) }
            }
            if !children.isEmpty {
                fact(say("Sub-sessions (\(children.count))", "Alt oturumlar (\(children.count))")) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(children) { jump($0) }
                    }
                }
            }
            if !left.isEmpty {
                fact(say("Former sub-sessions (\(left.count))", "Eski alt oturumlar (\(left.count))")) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(left) { kin($0) }
                    }
                }
            }
            fact(say("Session ID", "Oturum kimliği"), row.sessions.sorted().joined(separator: "\n"), mono: true)
            if !detail.files.isEmpty {
                fact(say("Transcripts (\(detail.files.count))", "Dökümler (\(detail.files.count))")) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(detail.files) { file in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(file.id).font(.mono).textSelection(.enabled)
                                Text(note(file)).font(.note).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
    }

    private func fill(_ use: ContextUse) -> some View {
        let tokens = use.limit.map { say("\(Texts.count(Int(use.tokens))) / \(Texts.count(Int($0))) tokens", "\(Texts.count(Int(use.tokens))) / \(Texts.count(Int($0))) token") }
            ?? say("\(Texts.count(Int(use.tokens))) tokens · limit unknown for \(use.model ?? "this model")", "\(Texts.count(Int(use.tokens))) token · \(use.model ?? "model") için sınır bilinmiyor")
        let time = use.at.flatMap { RewindTime.date($0) }.map { Texts.moment($0) }
        let notes = [time.map { (use.justCompacted ? say("compacted, no reply since: ", "sıkıştırıldı, sonra yanıt yok: ") : say("last reply ", "son yanıt ")) + $0 },
                     use.compactions > 0 ? say("compacted \(Texts.many(use.compactions, "time", "times"))", "\(use.compactions) kez sıkıştırılmış") : nil].compactMap { $0 }
        return HStack(spacing: 10) {
            if let share = use.share {
                let percent = Int((share * 100).rounded())
                Meter(value: share, height: 7, tint: share >= 0.8 ? Palette.yellow : Palette.green).frame(width: 120)
                Text(say("\(percent)%", "%\(percent)")).font(.rowStrong).monospacedDigit()
            }
            Text(tokens).monospacedDigit().textSelection(.enabled)
            Text(notes.joined(separator: " · ")).font(.note).foregroundStyle(Palette.muted).lineLimit(1)
        }
        .help(say("Tokens in context at Claude's last reply and their share of the model's limit. Claude compacts the conversation on its own near the limit.",
                  "Claude'un son yanıtında bağlamda duran token sayısı ve modelin sınırına oranı. Sınıra yaklaşınca Claude konuşmayı kendiliğinden sıkıştırır."))
    }

    private func note(_ file: SessionFile) -> String {
        var pieces = [file.current ? say("current", "şimdiki") : say("earlier", "önceki"),
                      file.size.map { say("\(Texts.size($0)) here", "burada \(Texts.size($0))") } ?? say("not on this Mac", "bu Mac'te yok")]
        if let stored = file.stored { pieces.append(say("\(Texts.size(stored)) \(Place.on) in \(Texts.many(file.parts, "part", "parts"))", "\(Place.on.headed) \(Texts.size(stored)), \(file.parts) parça")) }
        if file.extras > 0 { pieces.append(say("\(Texts.many(file.extras, "side file", "side files")) (\(Texts.size(file.extraBytes)))", "\(file.extras) yan dosya (\(Texts.size(file.extraBytes)))")) }
        if file.backups > 0 { pieces.append(say("\(Texts.many(file.backups, "file backup", "file backups")) (\(Texts.size(file.backupBytes)))", "\(file.backups) dosya yedeği (\(Texts.size(file.backupBytes)))")) }
        return pieces.joined(separator: " · ")
    }

    private func titleSource(_ copy: SessionCopy) -> String? {
        switch copy.text("titleSource") {
        case "user": return say("set by you", "siz verdiniz")
        case "auto", "tool": return say("set by Claude", "Claude verdi")
        default: return nil
        }
    }

    private func kind(_ copy: SessionCopy) -> String? {
        var pieces: [String] = []
        if let spawned = copy.object["spawnedFrom"] as? [String: Any] {
            if spawned["btw"] as? Bool == true {
                pieces.append(say("side chat (/btw)", "yan sohbet (/btw)"))
            } else if spawned["userFork"] as? Bool == true {
                pieces.append(say("forked by you", "sizin çatalladığınız oturum"))
            } else if spawned["sideSession"] as? Bool == true {
                pieces.append(say("side session", "yan oturum"))
            } else {
                pieces.append(say("started by another session", "başka bir oturumun açtığı oturum"))
            }
            if let name = spawned["name"] as? String, !name.isEmpty { pieces.append(say("name: \(name)", "adı: \(name)")) }
        }
        if copy.flag("lineageDetached") { pieces.append(say("detached from its parent", "üst oturumundan ayrılmış")) }
        if copy.flag("fromCliTranscript") { pieces.append(say("imported from a terminal session", "terminal oturumundan alınmış")) }
        if copy.flag("cronMade") { pieces.append(say("started by a scheduled task", "zamanlanmış görev açmış")) }
        return pieces.isEmpty ? nil : pieces.joined(separator: " · ")
    }

    private func link(_ title: String, _ address: String, _ note: String) -> some View {
        HStack(spacing: 6) {
            Button {
                if let url = URL(string: address) { NSWorkspace.shared.open(url) }
            } label: {
                Text(title).lineLimit(1)
            }
            .buttonStyle(.quiet(Palette.accentInk))
            .font(.row)
            .help(address)
            if !note.isEmpty { Text(note).font(.note).foregroundStyle(Palette.muted).lineLimit(1) }
        }
    }

    private var pinText: String {
        guard row.pinned else { return say("Not pinned", "Pinli değil") }
        let base = row.pinnedItself ? say("Pinned", "Pinli") : row.pinnedFromParent ? say("Pinned because its parent is pinned", "Üst oturumu pinli olduğu için pinli")
            : say("Pinned because a sub-session is pinned", "Alt oturumu pinli olduğu için pinli")
        if let place = detail.pinPlace { return base + " · " + say("#\(place) in Claude's pin order", "Claude'daki pin sırasında \(place).") }
        return row.pinnedItself ? base + " · " + say("no position yet", "sırası henüz yok") : base
    }

    private var marks: some View {
        let lead = detail.lead
        let summary = lead?.object["postTurnSummary"] as? [String: Any]
        let archive = (lead?.flag("isArchived") ?? row.archived)
            ? say("Archived", "Arşivli") + (when(lead?.number("archiveSetAtMs")).map { " · \($0)" } ?? "") : say("Not archived", "Arşivli değil")
        return Block(title: say("Metadata", "İşaretler"), rowHeight: 30) {
            fact(say("Name", "Ad"), [lead?.text("title") ?? row.title, lead.flatMap(titleSource), when(lead?.number("titleSetAtMs"))].compactMap { $0 }.joined(separator: " · "))
            fact(say("Previous names", "Önceki adlar"), lead?.words("previousTitles").joined(separator: " · "))
            fact(say("Pin", "Pin"), pinText)
            fact(say("Archive", "Arşiv"), archive + ((lead?.flag("autoArchiveExempt") ?? false) ? " · " + say("exempt from auto-archive", "otomatik arşivden muaf") : ""))
            fact(say("Kind", "Türü"), lead.flatMap(kind))
            if let prs = lead?.list("prs"), !prs.isEmpty {
                fact(say("Pull requests (\(prs.count))", "PR'lar (\(prs.count))")) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(prs.enumerated()), id: \.offset) { _, item in
                            link("#\(FieldText.plain(item["prNumber"] ?? "?")) · \(item["repo"] as? String ?? "")", item["url"] as? String ?? "",
                                 [item["state"] as? String, item["branch"] as? String].compactMap { $0 }.joined(separator: " · "))
                        }
                    }
                }
            }
            fact(say("Needs your action", "Sizden beklenen"), (summary?["needs_action"] as? String).flatMap { $0.isEmpty ? nil : $0 })
            fact(say("Last turn report", "Son tur raporu"), lead?.text("lastTurnReport"))
            fact(say("Error", "Hata"), [lead?.text("error"), when(lead?.number("errorAt"))].compactMap { $0 }.joined(separator: " · "))
        }
    }

    @ViewBuilder
    private var cutLayer: some View {
        if let asking {
            ZStack {
                Color.black.opacity(0.22)
                    .contentShape(.rect)
                    .onTapGesture { self.asking = nil }
                VStack(alignment: .leading, spacing: 10) {
                    Label(say("Delete the rewound message everywhere?", "Geri sarılan mesaj her yerden silinsin mi?"), systemImage: "trash.slash").font(.headline).foregroundStyle(Palette.red)
                    Text(what(asking)).font(.strong)
                    Text(say("This message and the replies to it are deleted from this Mac and from the current state \(Place.on) right away, and from your other Macs when they sync. This can't be undone. Your current conversation doesn't change.",
                             "Bu mesaj ve ona gelen yanıtlar bu Mac'ten ve \(Place.on)ki güncel hâlinden hemen, öteki Mac'lerden oralarda eşitleyince silinir. Geri getirilemez. Şimdiki konuşmanız değişmez."))
                        .foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    Text(say("It stays in \(Place.its) older commits and in Claude's own prompt history. If you typed a password, change the password too.",
                             "\(Place.its.headed) eski kayıtlarında ve Claude'un kendi istem geçmişinde kalır. Şifre yazdıysanız şifreyi de değiştirin."))
                        .foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    if asking.elsewhere {
                        Text(say("The same text also appears in the rest of the conversation; that part isn't deleted.", "Aynı metin konuşmanın kalan bölümünde de geçiyor; oradaki silinmez."))
                            .foregroundStyle(Palette.amber).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        Button(say("Cancel", "Vazgeç")) { self.asking = nil }.buttonStyle(.push(height: 28))
                        Button(say("Delete & Sync", "Sil ve eşitle")) {
                            model.cut(asking, title: row.title)
                            self.asking = nil
                            load()
                        }
                        .buttonStyle(.push(.danger, height: 28))
                    }
                    .padding(.top, 4)
                }
                .padding(18)
                .frame(width: 440, alignment: .leading)
                .background { PanelPlate() }
            }
        }
    }

    private func what(_ rewind: Rewind) -> String {
        [when(rewind.at), rewind.prompts > 0 ? say(Texts.many(rewind.prompts, "message of yours", "messages of yours"), "\(rewind.prompts) mesajınız") : nil, rewind.bytes > 0 ? Texts.size(rewind.bytes) : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func status(_ rewind: Rewind) -> String? {
        switch rewind.state {
        case .ready: return nil
        case .pending: return say("Deletion waits for the next sync", "Silme eşitlemeyi bekliyor")
        case .nothing: return say("Nothing to delete", "Silinecek mesaj yok")
        case .missing: return say("Its transcript isn't on this Mac", "Dökümü bu Mac'te yok")
        case .continued: return say("The transcript continued after the rewind", "Geri sarmadan sonra bu dökümde devam edilmiş")
        }
    }

    private var rewinds: some View {
        Block(title: say("Rewinds (\(detail.rewinds.count))", "Geri sarmalar (\(detail.rewinds.count))"),
              note: say("Messages you rewind in Claude leave the conversation but stay in the older transcript.", "Claude'da geri sardığınız mesajlar listeden kalkar ama eski dökümde durur."), rowHeight: 38) {
            ForEach(detail.rewinds) { rewind in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(what(rewind))
                        if shown.contains(rewind.id) {
                            Text(rewind.text).font(.note).foregroundStyle(Palette.muted).lineLimit(6).textSelection(.enabled)
                        }
                    }
                    Spacer(minLength: 8)
                    if let status = status(rewind) { Text(status).font(.note).foregroundStyle(Palette.muted).lineLimit(1) }
                    if !rewind.text.isEmpty {
                        Button(shown.contains(rewind.id) ? say("Hide", "Gizle") : say("Show Message", "Mesajı göster")) {
                            if shown.remove(rewind.id) == nil { shown.insert(rewind.id) }
                        }
                        .buttonStyle(.push(height: 22))
                    }
                    if rewind.state == .ready {
                        Button(say("Delete Everywhere…", "Her yerden sil…")) { asking = rewind }
                            .buttonStyle(.push(.danger, height: 22))
                            .disabled(model.busy != nil || model.isSyncing)
                    }
                }
                .padding(.vertical, 7)
            }
        }
    }

    private func badge(_ account: String) -> some View {
        let label = model.accountMarks[account] ?? "?"
        let tint = model.accountTints[account].map { AccountMarks.tints[$0] }
        return Text(label)
            .font(.system(size: label.count > 1 ? 9 : 10, weight: .bold))
            .foregroundStyle(tint?.ink ?? Palette.muted)
            .padding(.horizontal, label.count > 1 ? 3 : 0)
            .frame(minWidth: 17, minHeight: 17)
            .background(tint?.soft ?? Palette.fillDeep, in: .capsule)
    }

    private func place(_ copy: SessionCopy) -> String {
        switch copy.place {
        case .open: return say("In this account", "Açık")
        case .parked: return say("Removed from this account", "Kapalı (listeden çıkarılmış)")
        case .coming: return say("Only \(Place.on), arriving", "Yalnız \(Place.on), gelecek")
        }
    }

    private func connectors(_ copy: SessionCopy) -> String? {
        let names = copy.list("remoteMcpServersConfig").compactMap { $0["name"] as? String }
        return names.isEmpty ? nil : "\(names.count): " + names.joined(separator: ", ")
    }

    private var lines: [(label: String, value: (SessionCopy) -> String?)] {
        [
            (say("Status", "Durum"), { place($0) }),
            (say("Model", "Model"), { $0.text("model") }),
            (say("Effort", "Effort"), { $0.text("effort") }),
            (say("Permission mode", "İzin kipi"), { $0.text("permissionMode") }),
            (say("Last viewed", "Son bakış"), { when($0.number("lastFocusedAt")) }),
            (say("Last active", "Son etkinlik"), { when($0.number("lastActivityAt")) }),
            (say("Messages", "Mesaj"), { $0.number("completedTurns").map { Texts.count(Int($0)) } }),
            (say("Connectors", "Bağlayıcılar"), { connectors($0) }),
            (say("Organization", "Kuruluş"), { String($0.organization.prefix(8)) }),
        ]
    }

    private var accounts: some View {
        let copies = detail.copies
        let shown = lines.filter { line in copies.contains { line.value($0) != nil } }
        return Block(title: say("Accounts", "Hesaplar")) {
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .topLeading, horizontalSpacing: 22, verticalSpacing: 7) {
                    GridRow {
                        Color.clear.frame(width: Self.labelWidth, height: 1)
                        ForEach(copies) { copy in
                            HStack(spacing: 5) {
                                badge(copy.account)
                                Text(model.title(of: copy.account)).font(.rowStrong).lineLimit(1)
                            }
                        }
                    }
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                        GridRow {
                            Text(line.label).foregroundStyle(Palette.muted).frame(width: Self.labelWidth, alignment: .leading)
                            ForEach(copies) { copy in
                                Text(line.value(copy) ?? "—").foregroundStyle(line.value(copy) == nil ? Palette.faint : Palette.ink)
                                    .lineLimit(2).frame(maxWidth: 230, alignment: .leading).textSelection(.enabled)
                            }
                        }
                    }
                }
                .padding(.vertical, 12)
            }
        }
    }
}
