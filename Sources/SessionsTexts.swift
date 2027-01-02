import SwiftUI

extension SessionsPage {
    func describe(_ key: String, _ sample: SessionRow?) -> Bucket {
        switch model.sessionGrouping {
        case .none:
            return Bucket(id: key, title: "", detail: "", icon: "")
        case .folder:
            guard !key.isEmpty else { return Bucket(id: key, title: say("Unknown folder", "Klasörü bilinmeyen"), detail: "", icon: "questionmark.folder") }
            let short = (key as NSString).abbreviatingWithTildeInPath
            if short == "~" { return Bucket(id: key, title: say("Home folder", "Ev klasörü"), detail: "~", icon: "house") }
            return Bucket(id: key, title: (key as NSString).lastPathComponent, detail: short, icon: "folder")
        case .originAccount:
            if let account = sample?.originAccount, model.accounts.contains(where: { $0.id == account }) {
                return Bucket(id: key, title: address(account), detail: "", icon: "", account: account)
            }
            if let email = sample?.originEmail {
                return Bucket(id: key, title: email, detail: say("not on this Mac", "bu Mac'te yok"), icon: "person.crop.circle")
            }
            return Bucket(id: key, title: say("Unknown account", "Bilinmeyen hesap"), detail: "", icon: "person.crop.circle.badge.questionmark")
        case .originHost, .lastHost:
            let host = model.sessionGrouping == .originHost ? sample?.originHost : sample?.host
            if let host, !host.isEmpty {
                return Bucket(id: key, title: host == GitStore.hostName ? say("This Mac", "Bu Mac") : host, detail: host == GitStore.hostName ? host : "", icon: "laptopcomputer")
            }
            if model.sessionGrouping == .originHost, let home = sample?.originHome {
                let user = (home as NSString).lastPathComponent
                return Bucket(id: key, title: say("Unnamed Mac", "Adı bilinmeyen Mac"), detail: say("user \(user)", "\(user) kullanıcısı"), icon: "laptopcomputer")
            }
            return Bucket(id: key, title: say("Unknown Mac", "Bilinmeyen Mac"), detail: "", icon: "laptopcomputer")
        case .month:
            return Bucket(id: key, title: Texts.month(sample?.lastActivity ?? 0), detail: "", icon: "calendar")
        }
    }

    func arrange() -> (items: [Item], rows: [SessionRow], context: Set<String>) {
        let result = arranger.arrange()
        var items: [Item] = []
        for section in result.sections {
            if model.sessionGrouping != .none {
                var bucket = describe(section.key, section.sample)
                let members = section.members.filter { !result.context.contains($0.id) }
                bucket.count = members.count
                bucket.size = members.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
                for account in model.accounts {
                    bucket.on[account.id] = members.filter { $0.on.contains(account.id) }.count
                }
                items.append(.group(bucket))
            }
            items += section.shown.map { Item.row($0) }
        }
        return (items, result.rows, result.context)
    }

    func shortText(_ badge: Badge) -> String {
        switch badge.kind {
        case .fork: return say("will fork", "çatal olacak")
        case .waiting: return say("open in Claude", "Claude'da açık")
        case .busy: return say("running", "çalışıyor")
        case .coming: return say("remote only", "yalnız \(Place.on)")
        case .fresh: return say("local only", "yalnız burada")
        case .both: return say("push & pull", "iki yönde")
        case .down: return say("behind", "\(Place.name) ileride")
        case .up: return say("ahead", "burada ileride")
        case .sleeping: return say("won't pull", "inmeyecek")
        case .folder: return say("new folder", "klasör açılacak")
        case .kept: return say("not synced", "eşitlenmiyor")
        }
    }

    func badge(_ row: SessionRow) -> Badge? {
        if row.keptHere {
            return Badge(kind: .kept, icon: "nosign", text: say("Kept on this Mac · new messages are neither pushed nor pulled", "Bu Mac'te kalıyor · yeni mesajları ne gider ne iner"),
                         tint: Palette.muted, soft: Palette.fillDeep)
        }
        guard let preview = model.preview else { return nil }
        let folder = row.transcripts.contains { preview.flows[$0]?.folder == true }
        guard var found = flowBadge(row, preview) else {
            return folder ? Badge(kind: .folder, icon: "folder.badge.plus", text: say("Folder is missing · the sync creates it empty", "Klasörü yok · eşitlemede boş açılacak"),
                                  tint: Palette.accentInk, soft: Palette.accentSoft) : nil
        }
        if folder { found.text += say(" · its folder will be created", " · klasörü açılacak") }
        return found
    }

    private func flowBadge(_ row: SessionRow, _ preview: SyncPreview) -> Badge? {
        let flow = preview.flow(of: row)
        var here: Int?
        var there: Int?
        for owner in Set(row.transcripts.compactMap { preview.owners[$0] }) {
            here = SyncPreview.larger(here, preview.turns[owner]?.here)
            there = SyncPreview.larger(there, preview.turns[owner]?.there)
        }
        let size = { (bytes: Int64, english: String, turkish: String) in bytes > 0 ? " · \(Texts.size(bytes)) " + say(english, turkish) : "" }
        let count = { (value: Int?) in value.map { $0 > 0 ? " · " + Texts.messages($0) : "" } ?? "" }
        let ahead = { (one: Int?, two: Int?) -> String in
            guard let one, let two, one > two else { return "" }
            return " · +" + Texts.messages(one - two)
        }
        let quiet = (Palette.muted, Palette.fillDeep)
        let warm = (Palette.amber, Palette.amberSoft)
        let good = (Palette.greenInk, Palette.greenSoft)
        switch flow.kind(coming: !row.coming.isEmpty && row.on.isEmpty && row.parked.isEmpty) {
        case .fork?:
            return Badge(kind: .fork, icon: "arrow.triangle.branch", text: say("Diverged in two places · will be forked", "İki yerde ayrı ilerlemiş · çatal olacak"), tint: Palette.red, soft: Palette.redSoft)
        case .waiting?:
            return Badge(kind: .waiting, icon: "hourglass", text: say("\(Place.title) has new messages but the session is open in Claude · pulled once Claude closes it", "\(Place.on.headed) yeni mesajları var ama oturum Claude'da açık · Claude kapanınca inecek"), tint: quiet.0, soft: quiet.1)
        case .busy?:
            return Badge(kind: .busy, icon: "ellipsis.bubble.fill", text: say("Claude is working in this session right now · new messages are pushed when it's done", "Claude bu oturumda şu an çalışıyor · yeni mesajları bitince gidecek"), tint: quiet.0, soft: quiet.1)
        case .coming?:
            return Badge(kind: .coming, icon: "icloud.and.arrow.down", text: say("Only \(Place.on)", "Yalnız \(Place.on)") + count(there) + size(flow.down, "to pull", "gelecek"), tint: Palette.accentInk, soft: Palette.accentSoft)
        case .fresh?:
            return Badge(kind: .fresh, icon: "icloud.and.arrow.up", text: say("Only on this Mac", "Yalnız bu Mac'te") + count(here) + size(flow.up, "to push", "gidecek"), tint: good.0, soft: good.1)
        case .both?:
            return Badge(kind: .both, icon: "arrow.up.arrow.down", text: say("Changes in both directions", "İki yönde") + size(flow.down, "to pull", "inecek") + size(flow.up, "to push", "gidecek"), tint: warm.0, soft: warm.1)
        case .down?:
            return Badge(kind: .down, icon: "arrow.down", text: say("Behind \(Place.name)", "\(Place.title) ileride") + ahead(there, here) + size(flow.down, "to pull", "inecek"), tint: warm.0, soft: warm.1)
        case .up?:
            return Badge(kind: .up, icon: "arrow.up", text: say("Ahead of \(Place.name)", "Burada ileride") + ahead(here, there) + size(flow.up, "to push", "gidecek"), tint: good.0, soft: good.1)
        case .sleeping?:
            return Badge(kind: .sleeping, icon: "moon.zzz", text: say("Not in any account · won't be pulled", "Hiçbir hesapta açık değil · inmeyecek"), tint: quiet.0, soft: quiet.1)
        case nil:
            return nil
        }
    }

    private func detail(_ row: SessionRow) -> String {
        var pieces: [String] = []
        let day = Texts.day(row.lastActivity)
        if !day.isEmpty { pieces.append(day) }
        if let first = row.originHost, !first.isEmpty, first != row.host {
            pieces.append(first == GitStore.hostName ? say("created on this Mac", "ilk bu Mac") : say("created on \(first)", "ilk \(first)"))
        } else if row.originHome != nil {
            pieces.append(say("created on another Mac", "ilk başka Mac"))
        }
        if let host = row.host, !host.isEmpty {
            pieces.append(host == GitStore.hostName ? say("last used on this Mac", "son devam bu Mac") : say("last used on \(host)", "son devam \(host)"))
        }
        if !row.folder.isEmpty {
            let short = (row.folder as NSString).abbreviatingWithTildeInPath
            pieces.append(short == "~" ? short : (short as NSString).lastPathComponent)
        }
        if row.orphan { pieces.append(say("parent not listed", "üst oturumu listede yok")) }
        return pieces.joined(separator: " · ")
    }

    func whereabouts(_ row: SessionRow) -> String {
        if row.onlyRemote {
            return say("The conversation isn't on this Mac, only on GitHub. Check an account and sync to pull it.", "Konuşması bu Mac'te yok, yalnız GitHub'da. Bir hesabın kutusunu işaretleyip eşitleyince oradan iner.")
        }
        guard row.talkHere else {
            return row.size == nil ? say("Its file is neither on this Mac nor \(Place.on)", "Dosyası ne bu Mac'te ne \(Place.on)")
                : say("The transcript is neither on this Mac nor \(Place.on); only its side files remain", "Konuşma dökümü ne bu Mac'te ne \(Place.on); yalnız yan dosyaları duruyor")
        }
        let parts = say("Total of all its files on this Mac: transcripts (including older ones left by rewinds and continuations), sub-agent and tool output files, and Claude's file backups",
                        "Bu Mac'teki bütün dosyalarının toplamı: konuşma dökümleri (geri sarma ve devamlardan kalan eskiler dahil), alt ajan ve araç çıktısı dosyaları, Claude'un dosya yedekleri")
        if model.settings.remote.isEmpty { return parts }
        return (row.keptHere ? say("Kept on this Mac; not synced.", "Bu Mac'te kalıyor; eşitlenmiyor.")
                : row.onlyHere ? say("Only on this Mac, not \(Place.on) yet; the next sync pushes it.", "Yalnız bu Mac'te, henüz \(Place.on) değil; eşitleyince gider.")
                : say("On this Mac and on GitHub.", "Hem bu Mac'te hem GitHub'da.")) + "\n\n" + parts
    }

    func hint(_ row: SessionRow) -> String {
        var lines = [row.title]
        let summary = detail(row)
        if !summary.isEmpty { lines.append(summary) }
        var facts: [String] = []
        if let size = row.size { facts.append(Texts.size(size)) }
        if let turns = row.turns { facts.append(Texts.messages(turns)) }
        if row.pinned { facts.append(say("pinned", "pinli")) }
        if row.archived { facts.append(say("archived", "arşivli")) }
        if row.folderMissing { facts.append(say("folder missing on this Mac", "klasörü bu Mac'te yok")) }
        if !facts.isEmpty { lines.append(facts.joined(separator: " · ")) }
        if !row.folder.isEmpty { lines.append((row.folder as NSString).abbreviatingWithTildeInPath) }
        if let parent = row.parent, let title = model.rows.first(where: { $0.id == parent })?.title {
            lines.append(row.fork ? say("Forked from: \(title)", "Şu oturumdan çatallandı: \(title)") : say("Sub-session of: \(title)", "Şu oturumun alt oturumu: \(title)"))
        } else if row.orphan {
            lines.append(say("Started from another session; its parent isn't in the account lists on this Mac", "Başka bir oturumdan açılmış; üst oturumu bu Mac'teki hesap listelerinde yok"))
        }
        var origin: [String] = []
        if let account = row.originAccount {
            origin.append(model.title(of: account))
        } else if let email = row.originEmail {
            origin.append(email)
        }
        if let host = row.originHost, !host.isEmpty {
            origin.append(host == GitStore.hostName ? say("this Mac", "bu Mac") : host)
        } else if let home = row.originHome {
            let user = (home as NSString).lastPathComponent
            origin.append(say("a Mac whose name isn't known yet (user \(user))", "adı henüz bilinmeyen Mac (\(user) kullanıcısı)"))
        }
        if !origin.isEmpty { lines.append(say("Created in: ", "İlk açıldığı yer: ") + origin.joined(separator: " · ")) }
        lines.append(say("Click: all details · Right-click: move, archive, delete · ⌘-click: select", "Tık: bütün ayrıntılar · Sağ tık: gönder, arşivle, sil · ⌘ ile tık: seç"))
        return lines.joined(separator: "\n")
    }

    func cellHelp(_ row: SessionRow, _ account: Account, change: Bool?, isOn: Bool, coming: Bool, head: Bool) -> String {
        let name = account.title
        var text: String
        if coming {
            text = say("In this account's list \(Place.on); the next sync adds it to \(name)", "\(Place.on.headed) bu hesabın listesinde; eşitleyince \(name) hesabına gelecek")
        } else if let change {
            text = change ? say("Will be added to \(name) when you press Apply", "Uygula'ya basınca \(name) hesabının listesine eklenecek")
                : say("Will be removed from \(name) when you press Apply", "Uygula'ya basınca \(name) hesabının listesinden çıkarılacak")
        } else if !isOn && row.onlyRemote {
            text = (row.parked.contains(account.id) ? say("Removed from this account. ", "Bu hesaptan çıkarılmış. ") : say("Not in this account. ", "Bu hesapta açık değil. "))
                + say("Its file isn't on this Mac, only \(Place.on); check the box and sync to pull it.", "Dosyası bu Mac'te yok, yalnız \(Place.on); kutuyu işaretleyip eşitleyince oradan iner.")
        } else if !isOn && row.parked.contains(account.id) {
            text = say("Removed from this account; its file is still on this Mac. Check the box to bring it back.", "Bu hesaptan çıkarılmış, dosyası bu Mac'te duruyor. Kutuyu işaretlerseniz geri gelir.")
        } else {
            text = isOn ? say("In \(name)", "\(name) hesabının listesinde") : say("Not in \(name)", "\(name) hesabının listesinde değil")
        }
        if row.originAccount == account.id { text += "\n" + say("This session was created in this account.", "Bu oturum ilk bu hesapta açıldı.") }
        if isOn && row.parent != nil && row.detached.contains(account.id) {
            text += "\n" + say("Detached from its parent in this account; the parent's box doesn't affect it.", "Bu hesapta üst oturumundan ayrılmış; üst oturumun kutusu onu etkilemez.")
        }
        if head { text += "\n" + say("This box also adds or removes its sub-sessions.", "Bu kutu alt oturumlarını da birlikte açar ya da kapatır.") }
        return text
    }
}
