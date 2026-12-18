import CoreGraphics
import Foundation

enum CommandLineInterface {
    static let usage = """
        Kullanım: ClaudeGitSync --cli <komut> [seçenekler]

          sync            Bağlı depoyla (GitHub ya da başka bir git sunucusu) eşitle
          status          Ne gönderilip ne indirileceğini göster, hiçbir şey değiştirme
          look            GitHub'da bu Mac'e inmemiş değişiklik var mı, yalnız bak (hiçbir şey indirmez, yazmaz)
          preview         Eşitleyince her oturumda ne değişeceğini yaz (hiçbir şeyi değiştirmez)
          last            Son eşitlemenin özetini yaz
          log             Günlüğün son satırlarını yaz
          accounts        Bu Mac'teki Claude hesaplarını ve bulunan e-postaları yaz
          repos           GitHub hesabınızda bu uygulamanın yazdığı depoları, zamanlarıyla listele
          sessions        Oturumları ve hangi hesapların listesinde olduklarını yaz
          origins         Oturumların ilk açıldığı hesabı ve Mac'i dökümlerden bul
          assign O H on|off  O oturumunu, alt oturumlarıyla birlikte, H hesabının listesine ekle ya da listesinden çıkar
          archive O on|off   O oturumunu bu Mac'teki bütün hesaplarında arşivle ya da arşivden çıkar
          purge O disk|all   O oturumunun dosyalarını Mac'lerden (disk) ya da GitHub dahil her yerden (all) sil; eşitlemede uygulanır
                             Oturum bu Mac'te yoksa (yalnız GitHub'da) döküm ve oturum kimlikleri birlikte yazılır: purge D local_O all
          contained       Bütün mesajları üst oturumunda da olan oturumları bul ve yaz
          context O       O oturumunun context doluluğunu yaz: token, modelin sınırı, yüzde, sıkıştırma sayısı
          hide H on|off   H hesabını uygulamanın listelerinde gizle ya da yeniden göster; hiçbir şey silinmez
          move D O…       O oturumlarını D durumuna (active, archived, deleted) gönder; silinmiş olan önce geri getirilir
          holding O…      O oturumunun bütün mesajlarını içeren başka oturum var mı, yalnız onda kalan kaç yan dosya var
          rewinds O       O oturumunun geri sarmalarını ve silinebilecek mesaj sayısını yaz (metni yazmaz)
          cut O G         G geri sarmasının mesajını bütün Mac'lerden ve GitHub'ın son hâlinden sil; eşitlemede uygulanır
          set-remote R    Konuşmaların duracağı repoyu kaydet (GitHub için sahip/ad; başka sunucu için https ya da ssh adresi)
          inspect R       Repoya yalnız bakar (GitHub ya da başka sunucu): boş mu, bu uygulamanın mı, kullanılabilir mi
          address A       A adresinin nasıl okunduğunu yaz: tür, sunucu, kimlik, şifresi gizlenmiş hâli
          create-repo R   GitHub'da gizli repo oluştur ve kaydet
          init-repo       Boş depoya düzeni anlatan README'yi koy
          update [install]  GitHub'da yeni sürüm var mı bak; varsa indirip imzasını doğrula (install: uygulamanın yerine de kur)

          --remote R      Bu çalıştırma için repo (sahip/ad ya da tam adres)
          --root K        Claude verisinin durduğu ev klasörü (denemeler için)
          --home Y        Yollarda geçen ev klasörü adı (denemeler için)
          --state K       Uygulamanın durum klasörü
          --part-size N   Parça boyu (bayt)
          --batch-bytes N Tek gönderimin boyu (bayt)
          --claude open|closed
          --host AD       Bu bilgisayarın adı (denemeler için)
          --json          Sonucu JSON yaz
        """

    static func run(_ arguments: [String]) -> Int32 {
        guard let command = arguments.first else {
            print(usage)
            return 2
        }
        var paths = AppPaths.standard()
        var options = SyncOptions()
        var remote: String?
        var home: String?
        var state: String?
        var json = false
        var stopAfter: Double?
        var positional: [String] = []
        var rest = arguments.dropFirst()
        while let flag = rest.popFirst() {
            let value = { () -> String in rest.popFirst() ?? "" }
            switch flag {
            case "--remote": remote = value()
            case "--root": paths.root = URL(fileURLWithPath: value(), isDirectory: true)
            case "--home": home = value()
            case "--state": state = value()
            case "--part-size": options.partSize = Int64(value()) ?? options.partSize
            case "--batch-bytes": options.batchBytes = Int64(value()) ?? options.batchBytes
            case "--stop-after": stopAfter = Double(value())
            case "--claude": options.claudeRunning = value() == "open"
            case "--host": options.host = value()
            case "--json": json = true
            default:
                if flag.hasPrefix("--") {
                    print("Bilinmeyen seçenek: \(flag)\n\(usage)")
                    return 2
                }
                positional.append(flag)
            }
        }
        paths.home = home ?? paths.root.path
        paths.state = state.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? paths.root.appendingPathComponent(".local/share/claude-git-sync", isDirectory: true)
        var settings = Settings.load(paths.settingsFile)
        if let remote { settings.remote = remote }
        paths.remote = settings.remote
        Place.follow(settings)
        do {
            switch command {
            case "sync", "status":
                options.dryRun = command == "status"
                let engine = SyncEngine(paths: paths, settings: settings, options: options)
                if let seconds = stopAfter {
                    DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { engine.stop() }
                }
                if !json {
                    var last: SyncPhase?
                    engine.onProgress = { progress in
                        guard progress.phase != last else { return }
                        last = progress.phase
                        FileHandle.standardError.write(Data("… \(progress.phase.label)\n".utf8))
                    }
                }
                let report = try engine.run()
                print(json ? encoded(report) : describe(report))
                return report.problems.isEmpty ? 0 : 1
            case "window-id":
                guard let pid = positional.first.flatMap({ Int($0) }) else {
                    print(usage)
                    return 2
                }
                let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
                let every = positional.count > 1 && positional[1] == "all"
                for window in windows where (window[kCGWindowOwnerPID as String] as? Int) == pid && (every || (window[kCGWindowLayer as String] as? Int) == 0) {
                    if let number = window[kCGWindowNumber as String] as? Int { print(number) }
                }
                return 0
            case "table":
                guard let file = positional.first, let data = FileManager.default.contents(atPath: file),
                      let queries = try? JSONDecoder().decode([SessionQuery].self, from: data) else {
                    print("Kullanım: --cli table <sorgular.json>")
                    return 2
                }
                var rows = Assigner(paths: paths).rows()
                SessionSizes.attach(&rows, paths)
                let accounts = AccountDirectory.shown(paths)
                let describe = { (row: SessionRow, arranger: SessionArranger) -> [String: Any] in
                    var item: [String: Any] = [
                        "id": row.id, "title": row.title, "folder": row.folder, "lastActivity": row.lastActivity,
                        "on": row.on.sorted(), "parked": row.parked.sorted(), "archived": row.archived, "pinned": row.pinned, "itself": row.pinnedItself, "fromParent": row.pinnedFromParent, "onlyRemote": row.onlyRemote, "onlyHere": row.onlyHere, "inParent": row.inParent, "adopted": row.adopted,
                        "folderMissing": row.folderMissing, "fork": row.fork, "depth": row.depth, "originLabel": arranger.originLabel(row),
                    ]
                    item["size"] = row.size
                    item["turns"] = row.turns
                    item["created"] = row.created
                    item["originAccount"] = row.originAccount
                    item["originEmail"] = row.originEmail
                    item["originHost"] = row.originHost
                    item["originHome"] = row.originHome
                    item["host"] = row.host
                    item["parent"] = row.parent
                    return item
                }
                var results: [[String: Any]] = []
                for query in queries {
                    let arranger = query.arranger(rows: rows, accounts: accounts)
                    let arranged = arranger.arrange()
                    results.append([
                        "context": arranged.context.sorted(),
                        "below": SessionArranger.below(arranger.matched()),
                        "places": Dictionary(uniqueKeysWithValues: arranged.rows.compactMap { row in arranger.foundByPlace(row).map { (row.id, $0) } }),
                        "sections": arranged.sections.map { section in
                            ["key": section.key, "members": section.members.map(\.id), "rows": section.shown.map(\.id)] as [String: Any]
                        },
                    ])
                }
                let output: [String: Any] = ["accounts": accounts.map(\.id), "all": rows.map { describe($0, queries.first?.arranger(rows: rows, accounts: accounts) ?? SessionArranger(rows: rows, accounts: [])) }, "results": results]
                let encoded = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
                FileHandle.standardOutput.write(encoded)
                return 0
            case "init-repo":
                try SyncEngine(paths: paths, settings: settings, options: options).installTemplate()
                print("Depo şablonu hazır: \(settings.shown)")
                return 0
            case "snapshot":
                guard positional.count == 2 else {
                    print(usage)
                    return 2
                }
                try Snapshot.write(positional[0], to: URL(fileURLWithPath: positional[1]))
                return 0
            case "emails":
                let logins = AccountSwitcher.logins(paths: paths)
                let known = AccountDirectory.identifiers(paths).keys.sorted()
                print("doğrudan kaynaklardan:")
                for (account, email) in EmailFinder.direct(paths, logins: logins).sorted(by: { $0.key < $1.key }) {
                    print("   \(account.prefix(8))  \(email)")
                }
                print("dökümler ve Claude günlüğünden çıkarılan:")
                for (account, email) in EmailFinder.inferred(paths, accounts: known, taken: [:]).sorted(by: { $0.key < $1.key }) {
                    print("   \(account.prefix(8))  \(email)")
                }
                return 0
            case "icon":
                guard let target = positional.first else {
                    print(usage)
                    return 2
                }
                try IconMaker.write(to: URL(fileURLWithPath: target))
                return 0
            case "sessions":
                let rows = Assigner(paths: paths).rows()
                if json {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    print(String(decoding: try encoder.encode(rows), as: UTF8.self))
                } else {
                    for row in rows {
                        let listed = row.on.sorted().map { String($0.prefix(8)) }.joined(separator: ", ")
                        let removed = row.parked.sorted().map { String($0.prefix(8)) }.joined(separator: ", ")
                        print("\(row.id.prefix(8))  \(row.title)  listede: \(listed.isEmpty ? "-" : listed)" + (removed.isEmpty ? "" : "  çıkarılmış: \(removed)"))
                    }
                }
                return 0
            case "repos":
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "tr_TR")
                formatter.dateFormat = "d MMM yyyy HH:mm"
                let found = try GitHub.find()
                for repository in found {
                    let created = repository.created.map(formatter.string(from:)) ?? "?"
                    let pushed = repository.pushed.map(formatter.string(from:)) ?? "?"
                    let size = repository.hasData.map { $0 ? SyncEngine.megabytes(repository.kilobytes * 1024) : "boş" } ?? "ayrıntı alınamadı"
                    print("\(repository.name)  oluşturuldu \(created)  son güncelleme \(pushed)  \(repository.host ?? "?")  \(size)")
                }
                if found.isEmpty { print("Bu uygulamanın yazdığı bir depo bulunamadı") }
                return 0
            case "preview":
                options.dryRun = true
                let engine = SyncEngine(paths: paths, settings: settings, options: options)
                _ = try engine.run()
                guard let preview = engine.preview else {
                    print("Önizleme yapılamadı")
                    return 1
                }
                for (id, flow) in preview.flows.sorted(by: { $0.key < $1.key }) {
                    var kinds: [String] = []
                    if flow.fork { kinds.append("çatal") }
                    if flow.onlyThere { kinds.append("yalnız-github") }
                    if flow.onlyHere { kinds.append("yalnız-burada") }
                    if flow.down > 0 { kinds.append("inecek \(flow.down)") }
                    if flow.up > 0 { kinds.append("gidecek \(flow.up)") }
                    if flow.live { kinds.append("açık") }
                    if flow.dormant { kinds.append("uyuyor") }
                    if flow.busy { kinds.append("çalışıyor") }
                    if flow.folder { kinds.append("klasör") }
                    let turns = preview.owners[id].flatMap { preview.turns[$0] }
                    print("\(id)\t\(kinds.joined(separator: ","))\tmesaj \(turns?.here.map(String.init) ?? "-")/\(turns?.there.map(String.init) ?? "-")")
                }
                for path in preview.incoming.keys.sorted() {
                    print("gelecek-kayıt\t\(path)")
                }
                for path in preview.folders {
                    print("açılacak-klasör\t\(path)")
                }
                for record in preview.incoming.values.sorted(by: { $0.path < $1.path }) {
                    guard let session = record.object["sessionId"] as? String else { continue }
                    let known = preview.origins[session] ?? OriginSync(paths: paths, layout: Layout(paths: paths)).load()[session]?.origin
                    print("gelecek-köken\t\(session)\t\(known?.host ?? "-")")
                    for id in RecordRules.transcripts(record.object) {
                        if let host = preview.hosts[id] { print("son-devam\t\(id)\t\(host)") }
                    }
                }
                return 0
            case "update":
                Log.use(paths.state)
                guard let staged = try Updater.prepare(paths: paths) else {
                    print("Güncel: \(Log.number)")
                    return 0
                }
                print("\(staged.version) indirildi ve doğrulandı: \(staged.app.path)")
                guard positional.first == "install" else { return 0 }
                let lock = try FileLock(paths.lockFile)
                defer { lock.release() }
                try Updater.install(staged, paths: paths)
                print("Kuruldu: \(Bundle.main.bundleURL.path)")
                return 0
            case "log":
                Log.use(paths.state)
                guard let url = Log.latest, let text = try? String(contentsOf: url, encoding: .utf8) else {
                    print("Henüz günlük yok")
                    return 1
                }
                print(url.path)
                print(text.split(separator: "\n", omittingEmptySubsequences: false).suffix(200).joined(separator: "\n"))
                return 0
            case "last":
                guard let report = SyncReport.load(paths.reportFile) ?? paths.earlier("last-report").flatMap(SyncReport.load),
                      let finished = report.finished else {
                    print("Bu repoyla henüz eşitlenmedi")
                    return 1
                }
                print("Son eşitleme \(Texts.moment(finished)) · \(Texts.size(report.uploadedBytes)) gönderildi · \(Texts.size(report.downloadedBytes)) indi")
                return 0
            case "look":
                switch RemoteLook.check(paths: paths, settings: settings) {
                case .ahead(let host, let at):
                    print("GitHub'da bu Mac'e inmemiş değişiklik var" + (host.map { "; son gönderen \($0)" } ?? "") + (at.map { ", \(Texts.moment($0))" } ?? ""))
                    return 1
                case .failed(let reason):
                    print("GitHub'a bakılamadı: \(reason)")
                    return 2
                default:
                    print("GitHub'la aynı")
                    return 0
                }
            case "address":
                guard let given = positional.first, let address = GitAddress(given) else {
                    print("adres değil")
                    return 1
                }
                let kind = address.isGitHub ? "github" : address.isLocal ? "yerel" : address.isWeb ? "web" : "ssh"
                print("\(kind)\t\(address.host ?? "-")\t\(address.key)\t\(address.shown)\t\(address.bare ?? "-")")
                return 0
            case "inspect":
                if let given = positional.first, let address = GitAddress(given), !address.isGitHub {
                    let look = Elsewhere.inspect(address, host: options.host)
                    print("ad: \(address.shown)  boş: \(look.empty)  bizim: \(look.ours)  durum: \(look.state)")
                    if let problem = Elsewhere.problem(address, look.state) { print(problem) }
                    return 0
                }
                guard let given = positional.first, let name = GitHub.normalized(given, login: GitHub.login()) else {
                    print(usage)
                    return 2
                }
                let look = GitHub.inspect(name)
                print("ad: \(look.name ?? name)  boş: \(look.empty)  bizim: \(look.ours)  durum: \(look.state)")
                if let problem = GitHub.problem(look.name ?? name, look.state) { print(problem) }
                return 0
            case "origins":
                let found = OriginSync(paths: paths, layout: Layout(paths: paths)).refresh(host: options.host)
                if json {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    print(String(decoding: try encoder.encode(found), as: UTF8.self))
                } else {
                    print("\(found.count) oturumun ilk açıldığı yer biliniyor")
                }
                return 0
            case "assign":
                guard positional.count == 3, ["on", "off"].contains(positional[2]) else {
                    print(usage)
                    return 2
                }
                let assigner = Assigner(paths: paths)
                let rows = assigner.rows()
                let root = rows.first { $0.id == positional[0] || $0.transcripts.contains(positional[0]) }?.id ?? positional[0]
                let members = Assigner.family(of: root, in: rows, account: positional[1]).map(\.id)
                let changes = (members.isEmpty ? [root] : members).map { Assignment(row: $0, account: positional[1], on: positional[2] == "on") }
                let result = try assigner.apply(changes, claudeRunning: options.claudeRunning ?? ClaudeApp.isRunning)
                print("\(result.added) eklendi, \(result.restored) geri getirildi, \(result.removed) çıkarıldı")
                result.problems.forEach { FileHandle.standardError.write(Data("Sorun: \($0)\n".utf8)) }
                return result.problems.isEmpty ? 0 : 1
            case "purge":
                guard positional.count >= 2, let scope = PurgeScope(rawValue: positional[positional.count - 1]) else {
                    print(usage)
                    return 2
                }
                let given = Array(positional.dropLast())
                let purger = Purger(paths: paths, layout: Layout(paths: paths))
                if given.count == 1, let row = Assigner(paths: paths).rows().first(where: { $0.id == given[0] || $0.transcripts.contains(given[0]) }) {
                    let placed = purger.place([row], scope: scope, claudeRunning: options.claudeRunning ?? ClaudeApp.isRunning)
                    placed.requests.forEach(purger.add)
                    if !placed.problems.isEmpty {
                        print(placed.problems.joined(separator: "\n"))
                        return 1
                    }
                } else if scope == .all, given.count > 1, given.allSatisfy({ Layout.isSessionID($0.hasPrefix("local_") ? $0.dropFirst(6) : $0[...]) }) {
                    purger.add(PurgeRequest(scope: scope, ids: given.sorted(), title: "yalnız GitHub'da"))
                } else {
                    print("Oturum bulunamadı")
                    return 1
                }
                print("Silme isteği yazıldı; eşitlemede uygulanır")
                return 0
            case "context":
                guard let wanted = positional.first, let row = Assigner(paths: paths).rows().first(where: { $0.id == wanted || $0.transcripts.contains(wanted) || $0.sessions.contains(wanted) }) else {
                    print("Oturum bulunamadı")
                    return 1
                }
                guard let use = SessionDetail.load(row, paths: paths, incoming: []).context else {
                    print("bilinmiyor")
                    return 0
                }
                print("\(use.tokens)\t\(use.limit.map(String.init) ?? "-")\t\(use.share.map { String(Int(($0 * 100).rounded())) } ?? "-")\t\(use.compactions)\t\(use.justCompacted ? "sıkıştırıldı" : "-")\t\(use.model ?? "-")")
                return 0
            case "holding":
                guard let wanted = positional.first else {
                    print(usage)
                    return 2
                }
                let found = ContainmentScan(paths: paths, layout: Layout(paths: paths)).holdings(positional)
                for id in positional {
                    switch found[id] ?? .alone {
                    case .held(let title, let count): print("içinde\t\(title)\t\(count)")
                    case .together(let title): print("birlikte siliniyor\t\(title)")
                    default: print("yalnız")
                    }
                }
                return wanted.isEmpty ? 1 : 0
            case "move":
                guard positional.count >= 2, let shelf = SessionShelf(rawValue: positional[0]), shelf != .all else {
                    print(usage)
                    return 2
                }
                let assigner = Assigner(paths: paths)
                let rows = assigner.rows()
                let ids = Set(rows.filter { row in positional.dropFirst().contains { $0 == row.id || row.transcripts.contains($0) || row.sessions.contains($0) } }.map(\.id))
                var moves = SessionMoves(accounts: AccountDirectory.shown(paths).map(\.id), rows: rows)
                let hit = moves.affected(ids, to: shelf)
                moves.send(ids, to: shelf)
                let running = options.claudeRunning ?? ClaudeApp.isRunning
                var result = moves.pending.isEmpty ? AssignResult() : try assigner.apply(moves.pending.map { Assignment(row: $0.key.row, account: $0.key.account, on: $0.value) }
                    .sorted { ($0.row, $0.account) < ($1.row, $1.account) }, claudeRunning: running)
                if !moves.archive.isEmpty {
                    let archived = try assigner.archive(moves.archive.map { ArchiveChange(row: $0.key, archived: $0.value) }.sorted { $0.row < $1.row }, claudeRunning: running)
                    result.problems += archived.problems
                }
                print("\(hit.picked.count) oturum, \(hit.along.count) alt oturum gönderildi")
                result.problems.forEach { FileHandle.standardError.write(Data("Sorun: \($0)\n".utf8)) }
                return result.problems.isEmpty ? 0 : 1
            case "contained":
                ContainmentScan(paths: paths, layout: Layout(paths: paths)).refresh()
                let rows = Assigner(paths: paths).rows()
                for row in rows where row.inParent {
                    print("\(row.id)\t\(row.parent ?? "-")\t\(row.adopted ? "bağlandı" : "alt oturum")\t\(row.title)")
                }
                return 0
            case "rewinds", "cut":
                guard let wanted = positional.first, let row = Assigner(paths: paths).rows().first(where: { $0.id == wanted || $0.transcripts.contains(wanted) || $0.sessions.contains(wanted) }) else {
                    print("Oturum bulunamadı")
                    return 1
                }
                let found = SessionDetail.load(row, paths: paths, incoming: []).rewinds
                if command == "rewinds" {
                    for item in found { print("\(item.id)\t\(item.transcript)\t\(item.state)\t\(item.keep)\t\(item.bytes)\t\(item.prompts)\t\(item.elsewhere ? "başka yerde de var" : "-")") }
                    return 0
                }
                guard positional.count == 2, let item = found.first(where: { $0.id == positional[1] }), item.state == .ready else {
                    print("Silinecek geri sarma bulunamadı")
                    return 1
                }
                Cutter(paths: paths, layout: Layout(paths: paths)).add(item.cut(title: row.title))
                print("Silme isteği yazıldı; eşitlemede uygulanır")
                return 0
            case "archive":
                guard positional.count == 2, ["on", "off"].contains(positional[1]) else {
                    print(usage)
                    return 2
                }
                let result = try Assigner(paths: paths).archive([ArchiveChange(row: positional[0], archived: positional[1] == "on")],
                                                                claudeRunning: options.claudeRunning ?? ClaudeApp.isRunning)
                print("\(result.archived) arşivlendi, \(result.unarchived) arşivden çıkarıldı")
                result.problems.forEach { FileHandle.standardError.write(Data("Sorun: \($0)\n".utf8)) }
                return result.problems.isEmpty ? 0 : 1
            case "hide":
                guard positional.count == 2, ["on", "off"].contains(positional[1]), Layout.isSessionID(positional[0][...]) else {
                    print(usage)
                    return 2
                }
                HiddenAccounts(paths: paths).set(positional[0], hidden: positional[1] == "on")
                print(positional[1] == "on" ? "Hesap gizlendi" : "Hesap yeniden gösteriliyor")
                return 0
            case "accounts":
                for account in AccountDirectory.list(paths, detect: true) {
                    let marks = [account.isOpen ? "açık" : nil, account.canSwitch ? "girişi saklı" : nil, account.hidden ? "gizli" : nil].compactMap { $0 }.joined(separator: ", ")
                    print("\(account.id.prefix(8))  \(account.email ?? "e-posta bulunamadı")  \(account.sessions) oturum  \(marks)")
                }
                return 0
            case "set-remote", "create-repo":
                guard let given = positional.first else {
                    print(usage)
                    return 2
                }
                let elsewhere = GitAddress(given).flatMap { $0.isGitHub ? nil : $0 }
                guard let name = elsewhere?.text ?? GitHub.normalized(given, login: nil), command == "set-remote" || elsewhere == nil else {
                    print("Repo adresi anlaşılamadı: \(given) (örnek: sahip/repo, https://github.com/sahip/repo ya da git@sunucu:grup/repo.git; yeni repo yalnız GitHub'da açılır)")
                    return 2
                }
                if command == "create-repo" {
                    try GitHub.create(name)
                }
                settings.remote = name
                try settings.save(paths.settingsFile)
                print("Repo: \(name)")
                return 0
            default:
                print(usage)
                return 2
            }
        } catch {
            FileHandle.standardError.write(Data("Hata: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    static func encoded(_ report: SyncReport) -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(report)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    static func describe(_ report: SyncReport) -> String {
        let verb = report.dryRun ? ("gönderilecek", "inecek") : ("gönderildi", "indi")
        var lines = [
            "↑ \(report.uploadedFiles) dosya, \(SyncEngine.megabytes(report.uploadedBytes)) \(verb.0)" + (report.pushes > 0 ? " (\(report.pushes) gönderim)" : ""),
            "↓ \(report.downloadedFiles) dosya, \(SyncEngine.megabytes(report.downloadedBytes)) \(verb.1)",
            "= \(report.matchedFiles) dosya zaten aynı",
        ]
        let records = [
            (report.recordsSent, "gönderildi"), (report.recordsAdded, "eklendi"), (report.recordsUpdated, "güncellendi"),
            (report.recordsWaiting, "Claude kapanınca işlenecek"), (report.recordsPending, "dökümü gelince eklenecek"), (report.recordsShared, "öteki hesaplara işlendi"), (report.recordsForked, "çatallandı"), (report.recordsDeletedHere, "burada silinmiş"),
            (report.recordsRemoved, "hesap listesinden çıkarıldı"), (report.recordsRestored, "geri getirildi"),
            (report.removalsSent, "çıkarma GitHub'a işlendi"), (report.removalsCleared, "çıkarma geri alındı"),
            (report.removalsWaiting, "çıkarma Claude kapanınca yapılacak"),
        ].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        if !records.isEmpty {
            lines.append("Oturum kayıtları: " + records.joined(separator: ", "))
        }
        if report.needsRestart {
            lines.append("Yeni gelen oturumlar Claude yeniden başlatılınca listede görünür")
        }
        for fork in report.forks {
            lines.append("Konuşma iki yerde ayrı ilerlemiş: öteki sürüm ayrı oturum oldu → \(fork.name)")
        }
        for (title, items) in [("Çözülemeyen", report.conflicts), ("Açık olduğu için atlanan", report.live), ("Sorun", report.problems)] where !items.isEmpty {
            lines.append("\(title) (\(items.count)):")
            lines += items.map { "   \($0)" }
        }
        return lines.joined(separator: "\n")
    }
}
