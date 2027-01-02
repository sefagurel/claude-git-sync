import CoreGraphics
import Foundation

enum CommandLineInterface {
    static var usage: String {
        say("""
            Usage: ClaudeGitSync --cli <command> [options]

              sync            Sync with the connected repository (GitHub or another git server)
              status          Show what would be pushed and pulled, change nothing
              look            Only look whether GitHub has changes this Mac hasn't pulled (downloads and writes nothing)
              preview         Print what a sync would change in each session (changes nothing)
              last            Print a summary of the last sync
              log             Print the last lines of the log
              accounts        Print the Claude accounts on this Mac and the email addresses found
              repos           List the repositories this app wrote on your GitHub account, with their dates
              sessions        Print the sessions and which accounts list them
              origins         Find the account and the Mac each session was started on from the transcripts
              assign S A on|off  Add session S, with its sub-sessions, to account A's list or remove it
              archive S on|off   Archive session S in all its accounts on this Mac or take it out of the archive
              purge S disk|all   Delete session S's files from the Macs (disk) or from everywhere including GitHub (all); done in a sync
                                 If the session isn't on this Mac (only on GitHub), give its transcript and session ids together: purge T local_S all
              contained       Find and print the sessions whose messages are all in their parent session too
              context S       Print how full session S's context is: tokens, the model's limit, percent, number of compactions
              allow-secrets S Push session S although an access token was found in it
              hide A on|off   Hide account A in the app's lists or show it again; nothing is deleted
              keep S|F on|off    Keep session S, or the sessions in folder F, on this Mac only: nothing is pushed or pulled; what is in the repository stays
              move T S…       Move sessions S to state T (active, archived, deleted); a deleted one is restored first
              holding S…      Whether another session holds all of session S's messages, and how many side files only S has
              rewinds S       Print session S's rewinds and how many messages can be deleted (not their text)
              cut S R         Delete the messages of rewind R from every Mac and from GitHub's latest state; done in a sync
              set-remote R    Save the repository the conversations go to (owner/name for GitHub; an https or ssh address for another server)
              inspect R       Only look at a repository (GitHub or another server): is it empty, is it this app's, can it be used
              address A       Print how address A is read: kind, server, identity, and the address with its password hidden
              create-repo R   Create a private repository on GitHub and save it
              init-repo       Put the README that explains the layout in an empty repository
              copies [delete]   Count the safety copies older than 30 days; delete: delete them for good
              update [install]  Look for a new version on GitHub; download it and verify its signature (install: also put it in place of the app)

              --remote R      Repository for this run (owner/name or a full address)
              --root D        Home folder that holds Claude's data (for trials)
              --home P        Home folder as written in paths (for trials)
              --state D       The app's state folder
              --part-size N   Part size (bytes)
              --batch-bytes N Size of one push (bytes)
              --claude open|closed
              --host NAME     This computer's name (for trials)
              --json          Print the result as JSON
            """, """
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
              allow-secrets O İçinde erişim anahtarı bulunduğu için gönderilmeyen O oturumunu yine de göndermeye izin ver
              hide H on|off   H hesabını uygulamanın listelerinde gizle ya da yeniden göster; hiçbir şey silinmez
              keep O|K on|off    O oturumunu ya da K klasöründekileri yalnız bu Mac'te tut: ne gönderilir ne indirilir; repodaki silinmez
              move D O…       O oturumlarını D durumuna (active, archived, deleted) gönder; silinmiş olan önce geri getirilir
              holding O…      O oturumunun bütün mesajlarını içeren başka oturum var mı, yalnız onda kalan kaç yan dosya var
              rewinds O       O oturumunun geri sarmalarını ve silinebilecek mesaj sayısını yaz (metni yazmaz)
              cut O G         G geri sarmasının mesajını bütün Mac'lerden ve GitHub'ın son hâlinden sil; eşitlemede uygulanır
              set-remote R    Konuşmaların duracağı repoyu kaydet (GitHub için sahip/ad; başka sunucu için https ya da ssh adresi)
              inspect R       Repoya yalnız bakar (GitHub ya da başka sunucu): boş mu, bu uygulamanın mı, kullanılabilir mi
              address A       A adresinin nasıl okunduğunu yaz: tür, sunucu, kimlik, şifresi gizlenmiş hâli
              create-repo R   GitHub'da gizli repo oluştur ve kaydet
              init-repo       Boş depoya düzeni anlatan README'yi koy
              copies [delete]   30 günden eski güvenlik kopyalarını say; delete: onları kalıcı olarak sil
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
            """)
    }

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
                    print(say("Unknown option: \(flag)\n\(usage)", "Bilinmeyen seçenek: \(flag)\n\(usage)"))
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
                return report.problems.isEmpty && report.secrets.isEmpty ? 0 : 1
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
                    print(say("Usage: --cli table <queries.json>", "Kullanım: --cli table <sorgular.json>"))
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
                print(say("Repository template ready: \(settings.shown)", "Depo şablonu hazır: \(settings.shown)"))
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
                print(say("from direct sources:", "doğrudan kaynaklardan:"))
                for (account, email) in EmailFinder.direct(paths, logins: logins).sorted(by: { $0.key < $1.key }) {
                    print("   \(account.prefix(8))  \(email)")
                }
                print(say("worked out from transcripts and Claude's log:", "dökümler ve Claude günlüğünden çıkarılan:"))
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
                var rows = Assigner(paths: paths).rows()
                KeptHere(paths: paths).attach(&rows, try KeptHere(paths: paths).marks())
                if json {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    print(String(decoding: try encoder.encode(rows), as: UTF8.self))
                } else {
                    for row in rows {
                        let listed = row.on.sorted().map { String($0.prefix(8)) }.joined(separator: ", ")
                        let removed = row.parked.sorted().map { String($0.prefix(8)) }.joined(separator: ", ")
                        print(say("\(row.id.prefix(8))  \(row.title)  listed: \(listed.isEmpty ? "-" : listed)", "\(row.id.prefix(8))  \(row.title)  listede: \(listed.isEmpty ? "-" : listed)") + (removed.isEmpty ? "" : say("  removed: \(removed)", "  çıkarılmış: \(removed)")))
                    }
                }
                return 0
            case "repos":
                let formatter = DateFormatter()
                formatter.locale = Language.current.locale
                formatter.dateFormat = "d MMM yyyy HH:mm"
                let found = try GitHub.find()
                for repository in found {
                    let created = repository.created.map(formatter.string(from:)) ?? "?"
                    let pushed = repository.pushed.map(formatter.string(from:)) ?? "?"
                    let size = repository.hasData.map { $0 ? SyncEngine.megabytes(repository.kilobytes * 1024) : say("empty", "boş") } ?? say("details unavailable", "ayrıntı alınamadı")
                    print(say("\(repository.name)  created \(created)  last updated \(pushed)  \(repository.host ?? "?")  \(size)", "\(repository.name)  oluşturuldu \(created)  son güncelleme \(pushed)  \(repository.host ?? "?")  \(size)"))
                }
                if found.isEmpty { print(say("No repository written by this app was found", "Bu uygulamanın yazdığı bir depo bulunamadı")) }
                return 0
            case "preview":
                options.dryRun = true
                let engine = SyncEngine(paths: paths, settings: settings, options: options)
                _ = try engine.run()
                guard let preview = engine.preview else {
                    print(say("The preview couldn't be made", "Önizleme yapılamadı"))
                    return 1
                }
                for (id, flow) in preview.flows.sorted(by: { $0.key < $1.key }) {
                    var kinds: [String] = []
                    if flow.fork { kinds.append(say("fork", "çatal")) }
                    if flow.onlyThere { kinds.append(say("only-github", "yalnız-github")) }
                    if flow.onlyHere { kinds.append(say("only-here", "yalnız-burada")) }
                    if flow.down > 0 { kinds.append(say("to pull \(flow.down)", "inecek \(flow.down)")) }
                    if flow.up > 0 { kinds.append(say("to push \(flow.up)", "gidecek \(flow.up)")) }
                    if flow.live { kinds.append(say("open", "açık")) }
                    if flow.dormant { kinds.append(say("dormant", "uyuyor")) }
                    if flow.busy { kinds.append(say("busy", "çalışıyor")) }
                    if flow.folder { kinds.append(say("folder", "klasör")) }
                    let turns = preview.owners[id].flatMap { preview.turns[$0] }
                    print(say("\(id)\t\(kinds.joined(separator: ","))\tmessages \(turns?.here.map(String.init) ?? "-")/\(turns?.there.map(String.init) ?? "-")", "\(id)\t\(kinds.joined(separator: ","))\tmesaj \(turns?.here.map(String.init) ?? "-")/\(turns?.there.map(String.init) ?? "-")"))
                }
                for path in preview.incoming.keys.sorted() {
                    print(say("incoming-record\t\(path)", "gelecek-kayıt\t\(path)"))
                }
                for path in preview.folders {
                    print(say("folder-to-create\t\(path)", "açılacak-klasör\t\(path)"))
                }
                for record in preview.incoming.values.sorted(by: { $0.path < $1.path }) {
                    guard let session = record.object["sessionId"] as? String else { continue }
                    let known = preview.origins[session] ?? OriginSync(paths: paths, layout: Layout(paths: paths)).load()[session]?.origin
                    print(say("incoming-origin\t\(session)\t\(known?.host ?? "-")", "gelecek-köken\t\(session)\t\(known?.host ?? "-")"))
                    for id in RecordRules.transcripts(record.object) {
                        if let host = preview.hosts[id] { print(say("last-continued\t\(id)\t\(host)", "son-devam\t\(id)\t\(host)")) }
                    }
                }
                return 0
            case "copies":
                let copies = FileOps.oldCopies(paths)
                guard positional.first == "delete" else {
                    print(say("Safety copies older than \(FileOps.oldCopyDays) days: \(copies.count)", "\(FileOps.oldCopyDays) günden eski güvenlik kopyası: \(copies.count)"))
                    return 0
                }
                Log.use(paths.state)
                let left = FileOps.deleteCopies(copies)
                print(say("\(copies.count - left) deleted, \(left) couldn't be deleted", "\(copies.count - left) silindi, \(left) silinemedi"))
                return left == 0 ? 0 : 1
            case "update":
                Log.use(paths.state)
                guard let staged = try Updater.prepare(paths: paths) else {
                    print(say("Up to date: \(Log.number)", "Güncel: \(Log.number)"))
                    return 0
                }
                print(say("\(staged.version) downloaded and verified: \(staged.app.path)", "\(staged.version) indirildi ve doğrulandı: \(staged.app.path)"))
                guard positional.first == "install" else { return 0 }
                let lock = try FileLock(paths.lockFile)
                defer { lock.release() }
                try Updater.install(staged, paths: paths)
                print(say("Installed: \(Bundle.main.bundleURL.path)", "Kuruldu: \(Bundle.main.bundleURL.path)"))
                return 0
            case "newer":
                guard positional.count == 2 else {
                    print(usage)
                    return 2
                }
                print(Updater.newer(positional[0], than: positional[1]))
                return 0
            case "log":
                Log.use(paths.state)
                guard let url = Log.latest, let text = try? String(contentsOf: url, encoding: .utf8) else {
                    print(say("No log yet", "Henüz günlük yok"))
                    return 1
                }
                print(url.path)
                print(text.split(separator: "\n", omittingEmptySubsequences: false).suffix(200).joined(separator: "\n"))
                return 0
            case "last":
                guard let report = SyncReport.load(paths.reportFile) ?? paths.earlier("last-report").flatMap(SyncReport.load),
                      let finished = report.finished else {
                    print(say("Not synced with this repository yet", "Bu repoyla henüz eşitlenmedi"))
                    return 1
                }
                print(say("Last sync \(Texts.moment(finished)) · \(Texts.size(report.uploadedBytes)) pushed · \(Texts.size(report.downloadedBytes)) pulled", "Son eşitleme \(Texts.moment(finished)) · \(Texts.size(report.uploadedBytes)) gönderildi · \(Texts.size(report.downloadedBytes)) indi"))
                return 0
            case "look":
                switch RemoteLook.check(paths: paths, settings: settings) {
                case .ahead(let host, let at):
                    print(say("GitHub has changes this Mac hasn't pulled", "GitHub'da bu Mac'e inmemiş değişiklik var") + (host.map { say("; last pushed by \($0)", "; son gönderen \($0)") } ?? "") + (at.map { ", \(Texts.moment($0))" } ?? ""))
                    return 1
                case .failed(let reason):
                    print(say("GitHub couldn't be checked: \(reason)", "GitHub'a bakılamadı: \(reason)"))
                    return 2
                default:
                    print(say("Same as GitHub", "GitHub'la aynı"))
                    return 0
                }
            case "address":
                guard let given = positional.first, let address = GitAddress(given) else {
                    print(say("not an address", "adres değil"))
                    return 1
                }
                let kind = address.isGitHub ? "github" : address.isLocal ? say("local", "yerel") : address.isWeb ? "web" : "ssh"
                print("\(kind)\t\(address.host ?? "-")\t\(address.key)\t\(address.shown)\t\(address.bare ?? "-")")
                return 0
            case "inspect":
                if let given = positional.first, let address = GitAddress(given), !address.isGitHub {
                    let look = Elsewhere.inspect(address, host: options.host)
                    print(say("name: \(address.shown)  empty: \(look.empty)  ours: \(look.ours)  state: \(look.state)", "ad: \(address.shown)  boş: \(look.empty)  bizim: \(look.ours)  durum: \(look.state)"))
                    if let problem = Elsewhere.problem(address, look.state) { print(problem) }
                    return 0
                }
                guard let given = positional.first, let name = GitHub.normalized(given, login: GitHub.login()) else {
                    print(usage)
                    return 2
                }
                let look = GitHub.inspect(name)
                print(say("name: \(look.name ?? name)  empty: \(look.empty)  ours: \(look.ours)  state: \(look.state)", "ad: \(look.name ?? name)  boş: \(look.empty)  bizim: \(look.ours)  durum: \(look.state)"))
                if let problem = GitHub.problem(look.name ?? name, look.state) { print(problem) }
                return 0
            case "web-address":
                print(positional.first.flatMap { GitAddress($0) }.flatMap(Elsewhere.publicURL) ?? "-")
                return 0
            case "origins":
                let found = OriginSync(paths: paths, layout: Layout(paths: paths)).refresh(host: options.host)
                if json {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    print(String(decoding: try encoder.encode(found), as: UTF8.self))
                } else {
                    print(say("Where \(found.count) sessions were started is known", "\(found.count) oturumun ilk açıldığı yer biliniyor"))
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
                print(say("\(result.added) added, \(result.restored) restored, \(result.removed) removed", "\(result.added) eklendi, \(result.restored) geri getirildi, \(result.removed) çıkarıldı"))
                result.problems.forEach { FileHandle.standardError.write(Data(say("Problem: \($0)\n", "Sorun: \($0)\n").utf8)) }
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
                    purger.add(PurgeRequest(scope: scope, ids: given.sorted(), title: say("only on GitHub", "yalnız GitHub'da")))
                } else {
                    print(say("Session not found", "Oturum bulunamadı"))
                    return 1
                }
                print(say("Deletion request saved; it is carried out in a sync", "Silme isteği yazıldı; eşitlemede uygulanır"))
                return 0
            case "context":
                guard let wanted = positional.first, let row = Assigner(paths: paths).rows().first(where: { $0.id == wanted || $0.transcripts.contains(wanted) || $0.sessions.contains(wanted) }) else {
                    print(say("Session not found", "Oturum bulunamadı"))
                    return 1
                }
                guard let use = SessionDetail.load(row, paths: paths, incoming: []).context else {
                    print(say("unknown", "bilinmiyor"))
                    return 0
                }
                print("\(use.tokens)\t\(use.limit.map(String.init) ?? "-")\t\(use.share.map { String(Int(($0 * 100).rounded())) } ?? "-")\t\(use.compactions)\t\(use.justCompacted ? say("compacted", "sıkıştırıldı") : "-")\t\(use.model ?? "-")")
                return 0
            case "holding":
                guard let wanted = positional.first else {
                    print(usage)
                    return 2
                }
                let found = ContainmentScan(paths: paths, layout: Layout(paths: paths)).holdings(positional)
                for id in positional {
                    switch found[id] ?? .alone {
                    case .held(let title, let count): print(say("held in\t\(title)\t\(count)", "içinde\t\(title)\t\(count)"))
                    case .together(let title): print(say("deleted together\t\(title)", "birlikte siliniyor\t\(title)"))
                    default: print(say("alone", "yalnız"))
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
                print(say("\(hit.picked.count) sessions, \(hit.along.count) sub-sessions moved", "\(hit.picked.count) oturum, \(hit.along.count) alt oturum gönderildi"))
                result.problems.forEach { FileHandle.standardError.write(Data(say("Problem: \($0)\n", "Sorun: \($0)\n").utf8)) }
                return result.problems.isEmpty ? 0 : 1
            case "contained":
                ContainmentScan(paths: paths, layout: Layout(paths: paths)).refresh()
                let rows = Assigner(paths: paths).rows()
                for row in rows where row.inParent {
                    print("\(row.id)\t\(row.parent ?? "-")\t\(row.adopted ? say("attached", "bağlandı") : say("sub-session", "alt oturum"))\t\(row.title)")
                }
                return 0
            case "rewinds", "cut":
                guard let wanted = positional.first, let row = Assigner(paths: paths).rows().first(where: { $0.id == wanted || $0.transcripts.contains(wanted) || $0.sessions.contains(wanted) }) else {
                    print(say("Session not found", "Oturum bulunamadı"))
                    return 1
                }
                let found = SessionDetail.load(row, paths: paths, incoming: []).rewinds
                if command == "rewinds" {
                    for item in found { print("\(item.id)\t\(item.transcript)\t\(item.state)\t\(item.keep)\t\(item.bytes)\t\(item.prompts)\t\(item.elsewhere ? say("also elsewhere", "başka yerde de var") : "-")") }
                    return 0
                }
                guard positional.count == 2, let item = found.first(where: { $0.id == positional[1] }), item.state == .ready else {
                    print(say("No rewind to delete was found", "Silinecek geri sarma bulunamadı"))
                    return 1
                }
                Cutter(paths: paths, layout: Layout(paths: paths)).add(item.cut(title: row.title))
                print(say("Deletion request saved; it is carried out in a sync", "Silme isteği yazıldı; eşitlemede uygulanır"))
                return 0
            case "archive":
                guard positional.count == 2, ["on", "off"].contains(positional[1]) else {
                    print(usage)
                    return 2
                }
                let result = try Assigner(paths: paths).archive([ArchiveChange(row: positional[0], archived: positional[1] == "on")],
                                                                claudeRunning: options.claudeRunning ?? ClaudeApp.isRunning)
                print(say("\(result.archived) archived, \(result.unarchived) taken out of the archive", "\(result.archived) arşivlendi, \(result.unarchived) arşivden çıkarıldı"))
                result.problems.forEach { FileHandle.standardError.write(Data(say("Problem: \($0)\n", "Sorun: \($0)\n").utf8)) }
                return result.problems.isEmpty ? 0 : 1
            case "hide":
                guard positional.count == 2, ["on", "off"].contains(positional[1]), Layout.isSessionID(positional[0][...]) else {
                    print(usage)
                    return 2
                }
                HiddenAccounts(paths: paths).set(positional[0], hidden: positional[1] == "on")
                print(positional[1] == "on" ? say("Account hidden", "Hesap gizlendi") : say("Account shown again", "Hesap yeniden gösteriliyor"))
                return 0
            case "allow-secrets":
                let holds = (SyncReport.load(paths.reportFile)?.secrets ?? []).filter { $0.session == positional.first }
                guard !holds.isEmpty else {
                    print(say("No access token is held back for this session", "Bu oturum için bekletilen bir anahtar yok"))
                    return 1
                }
                AllowedSecrets(paths: paths).add(holds.flatMap(\.marks))
                print(say("It will be pushed in the next sync", "Sonraki eşitlemede gönderilecek"))
                return 0
            case "keep":
                guard positional.count == 2, ["on", "off"].contains(positional[1]) else {
                    print(usage)
                    return 2
                }
                var names: Set<String> = [positional[0]]
                if !positional[0].hasPrefix("/") {
                    let find = { (rows: [SessionRow]) in rows.first { KeptHere.names($0).contains(positional[0]) } }
                    var found = find(Assigner(paths: paths).rows())
                    if found == nil {
                        options.dryRun = true
                        let engine = SyncEngine(paths: paths, settings: settings, options: options)
                        _ = try engine.run()
                        found = find(Assigner(paths: paths).rows(incoming: engine.preview?.listed ?? [:]))
                    }
                    guard let row = found else {
                        print(say("Session not found", "Oturum bulunamadı"))
                        return 1
                    }
                    names = KeptHere.names(row)
                }
                try KeptHere(paths: paths).set(names, kept: positional[1] == "on")
                print(positional[1] == "on" ? say("It stays on this Mac only", "Yalnız bu Mac'te kalacak") : say("It will sync again", "Yeniden eşitlenecek"))
                return 0
            case "accounts":
                for account in AccountDirectory.list(paths, detect: true) {
                    let marks = [account.isOpen ? say("open", "açık") : nil, account.canSwitch ? say("sign-in saved", "girişi saklı") : nil, account.hidden ? say("hidden", "gizli") : nil].compactMap { $0 }.joined(separator: ", ")
                    print("\(account.id.prefix(8))  \(account.email ?? say("no email found", "e-posta bulunamadı"))  \(Texts.sessions(account.sessions))  \(marks)")
                }
                return 0
            case "set-remote", "create-repo":
                guard let given = positional.first else {
                    print(usage)
                    return 2
                }
                let elsewhere = GitAddress(given).flatMap { $0.isGitHub ? nil : $0 }
                guard let name = elsewhere?.text ?? GitHub.normalized(given, login: nil), command == "set-remote" || elsewhere == nil else {
                    print(say("Repository address not understood: \(given) (examples: owner/repo, https://github.com/owner/repo or git@server:group/repo.git; a new repository can only be created on GitHub)", "Repo adresi anlaşılamadı: \(given) (örnek: sahip/repo, https://github.com/sahip/repo ya da git@sunucu:grup/repo.git; yeni repo yalnız GitHub'da açılır)"))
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
            FileHandle.standardError.write(Data(say("Error: \(error.localizedDescription)\n", "Hata: \(error.localizedDescription)\n").utf8))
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
        let verb = report.dryRun ? (say("to push", "gönderilecek"), say("to pull", "inecek")) : (say("pushed", "gönderildi"), say("pulled", "indi"))
        var lines = [
            say("↑ \(report.uploadedFiles) files, \(SyncEngine.megabytes(report.uploadedBytes)) \(verb.0)", "↑ \(report.uploadedFiles) dosya, \(SyncEngine.megabytes(report.uploadedBytes)) \(verb.0)") + (report.pushes > 0 ? say(" (\(report.pushes) pushes)", " (\(report.pushes) gönderim)") : ""),
            say("↓ \(report.downloadedFiles) files, \(SyncEngine.megabytes(report.downloadedBytes)) \(verb.1)", "↓ \(report.downloadedFiles) dosya, \(SyncEngine.megabytes(report.downloadedBytes)) \(verb.1)"),
            say("= \(report.matchedFiles) files already the same", "= \(report.matchedFiles) dosya zaten aynı"),
        ]
        let records = [
            (report.recordsSent, say("pushed", "gönderildi")), (report.recordsAdded, say("added", "eklendi")), (report.recordsUpdated, say("updated", "güncellendi")),
            (report.recordsWaiting, say("to be written when Claude quits", "Claude kapanınca işlenecek")), (report.recordsPending, say("to be added when the transcript arrives", "dökümü gelince eklenecek")), (report.recordsShared, say("copied to the other accounts", "öteki hesaplara işlendi")), (report.recordsForked, say("forked", "çatallandı")), (report.recordsDeletedHere, say("deleted here", "burada silinmiş")),
            (report.recordsRemoved, say("removed from an account's list", "hesap listesinden çıkarıldı")), (report.recordsRestored, say("restored", "geri getirildi")),
            (report.removalsSent, say("removals written to GitHub", "çıkarma GitHub'a işlendi")), (report.removalsCleared, say("removals undone", "çıkarma geri alındı")),
            (report.removalsWaiting, say("removals to be made when Claude quits", "çıkarma Claude kapanınca yapılacak")),
        ].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        if !records.isEmpty {
            lines.append(say("Session records: ", "Oturum kayıtları: ") + records.joined(separator: ", "))
        }
        if report.needsRestart {
            lines.append(say("New sessions show in the list after Claude is restarted", "Yeni gelen oturumlar Claude yeniden başlatılınca listede görünür"))
        }
        for fork in report.forks {
            lines.append(say("The conversation went on in two places: the other version became a separate session → \(fork.name)", "Konuşma iki yerde ayrı ilerlemiş: öteki sürüm ayrı oturum oldu → \(fork.name)"))
        }
        for hold in report.secrets {
            lines.append(say("Not pushed, holds an access token (\(hold.kinds.joined(separator: ", "))): \(hold.title) · \(hold.session)",
                             "Gönderilmedi, içinde erişim anahtarı var (\(hold.kinds.joined(separator: ", "))): \(hold.title) · \(hold.session)"))
        }
        for (title, items) in [(say("Unresolved", "Çözülemeyen"), report.conflicts), (say("Skipped because open", "Açık olduğu için atlanan"), report.live), (say("Problem", "Sorun"), report.problems)] where !items.isEmpty {
            lines.append("\(title) (\(items.count)):")
            lines += items.map { "   \($0)" }
        }
        return lines.joined(separator: "\n")
    }
}
