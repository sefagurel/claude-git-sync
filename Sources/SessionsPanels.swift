import SwiftUI

extension SessionsPage {
    struct Chip: Identifiable {
        var id: String
        var title: String
        var remove: () -> Void
    }

    struct Choice: Identifiable {
        var id: String
        var title: String
        var count: Int?
        var account: String?
        var isOn: Bool
        var toggle: () -> Void
    }

    static let panelWidth: CGFloat = 440
    static let labelWidth: CGFloat = 146

    func hostTitle(_ host: String) -> String {
        host.isEmpty ? say("Unknown", "Bilinmeyen") : host == GitStore.hostName ? say("This Mac (\(host))", "Bu Mac (\(host))") : host
    }

    private func hosts(_ path: KeyPath<SessionRow, String?>) -> [String] {
        Array(Set(model.rows.map { $0[keyPath: path] ?? "" })).sorted {
            ($0 == GitStore.hostName ? 0 : $0.isEmpty ? 2 : 1, $0) < ($1 == GitStore.hostName ? 0 : $1.isEmpty ? 2 : 1, $1)
        }
    }

    private func flip<Value: Hashable>(_ path: WritableKeyPath<SessionFilter, Set<Value>>, _ value: Value) {
        if model.sessionFilter[keyPath: path].remove(value) == nil { model.sessionFilter[keyPath: path].insert(value) }
    }

    func clearFilters() {
        model.sessionFilter = SessionFilter()
        model.sessionScope = .all
    }

    var chips: [Chip] {
        var list: [Chip] = []
        let filter = model.sessionFilter
        if scope != .all {
            list.append(Chip(id: "scope", title: scope.title) { model.sessionScope = .all })
        }
        for account in model.accounts {
            guard let presence = filter.accounts[account.id] else { continue }
            let title = presence == .on ? say("In \(account.title)", "\(account.title) hesabında açık")
                : presence == .off ? say("Not in \(account.title)", "\(account.title) hesabında kapalı") : say("Highlight \(account.title)", "\(account.title) sütunu vurgulu")
            list.append(Chip(id: "c" + account.id, title: title) { model.sessionFilter.accounts[account.id] = nil })
        }
        for account in filter.originAccounts.sorted() {
            list.append(Chip(id: "a" + account, title: say("Origin: ", "İlk hesap: ") + (account.isEmpty ? say("unknown", "bilinmeyen") : address(account))) { model.sessionFilter.originAccounts.remove(account) })
        }
        for host in filter.originHosts.sorted() {
            list.append(Chip(id: "o" + host, title: say("Origin Mac: ", "İlk Mac: ") + hostTitle(host)) { model.sessionFilter.originHosts.remove(host) })
        }
        for host in filter.lastHosts.sorted() {
            list.append(Chip(id: "l" + host, title: say("Last used on: ", "Son devam: ") + hostTitle(host)) { model.sessionFilter.lastHosts.remove(host) })
        }
        for period in SessionPeriod.allCases where filter.periods.contains(period) {
            list.append(Chip(id: "p" + period.rawValue, title: period.title) { model.sessionFilter.periods.remove(period) })
        }
        for value in [true, false] where filter.pins.contains(value) {
            list.append(Chip(id: "n\(value)", title: value ? say("Pinned", "Pinli") : say("Not pinned", "Pinsiz")) { model.sessionFilter.pins.remove(value) })
        }
        for value in [true, false] where filter.archive.contains(value) {
            list.append(Chip(id: "r\(value)", title: value ? say("Archived", "Arşivli") : say("Not archived", "Arşivsiz")) { model.sessionFilter.archive.remove(value) })
        }
        for removal in SessionRemoval.allCases where filter.deleted.contains(removal) {
            list.append(Chip(id: "d" + removal.rawValue, title: removal.title) { model.sessionFilter.deleted.remove(removal) })
        }
        for flag in SessionFlag.allCases where filter.flags.contains(flag) {
            list.append(Chip(id: "f" + flag.rawValue, title: flag.title) { model.sessionFilter.flags.remove(flag) })
        }
        return list
    }

    private func choices(_ field: Field) -> [Choice] {
        let rows = model.rows
        let filter = model.sessionFilter
        let now = Date()
        switch field {
        case .sort:
            return SessionSort.allCases.map { sort in
                Choice(id: sort.rawValue, title: sort.title, isOn: model.sessionSort == sort) { model.sessionSort = sort }
            }
        case .group:
            return SessionGrouping.allCases.map { grouping in
                Choice(id: grouping.rawValue, title: grouping.title, isOn: model.sessionGrouping == grouping) { model.sessionGrouping = grouping }
            }
        case .originAccount:
            let strangers = rows.filter { row in !model.accounts.contains { $0.id == row.originAccount } }.count
            var list = model.accounts.map { account in
                Choice(id: account.id, title: account.title, count: rows.filter { $0.originAccount == account.id }.count, account: account.id,
                       isOn: filter.originAccounts.contains(account.id)) { flip(\.originAccounts, account.id) }
            }
            if strangers > 0 {
                list.append(Choice(id: "?", title: say("Unknown or not on this Mac", "Bu Mac'te olmayan ya da bilinmeyen"), count: strangers, isOn: filter.originAccounts.contains("")) { flip(\.originAccounts, "") })
            }
            return list
        case .originHost:
            return hosts(\.originHost).map { host in
                Choice(id: "h" + host, title: hostTitle(host), count: rows.filter { ($0.originHost ?? "") == host }.count, isOn: filter.originHosts.contains(host)) { flip(\.originHosts, host) }
            }
        case .lastHost:
            return hosts(\.host).map { host in
                Choice(id: "h" + host, title: hostTitle(host), count: rows.filter { ($0.host ?? "") == host }.count, isOn: filter.lastHosts.contains(host)) { flip(\.lastHosts, host) }
            }
        case .period:
            return SessionPeriod.allCases.map { period in
                Choice(id: period.rawValue, title: period.title, count: rows.filter { period.contains($0.lastActivity, now: now) }.count, isOn: filter.periods.contains(period)) { flip(\.periods, period) }
            }
        case .pin:
            return [true, false].map { value in
                Choice(id: "\(value)", title: value ? say("Pinned", "Pinli") : say("Not pinned", "Pinsiz"), count: rows.filter { $0.pinned == value }.count, isOn: filter.pins.contains(value)) { flip(\.pins, value) }
            }
        case .archive:
            return [true, false].map { value in
                Choice(id: "\(value)", title: value ? say("Archived", "Arşivli") : say("Not archived", "Arşivsiz"), count: rows.filter { $0.archived == value }.count, isOn: filter.archive.contains(value)) { flip(\.archive, value) }
            }
        case .removal:
            let accounts = known
            return SessionRemoval.allCases.map { removal in
                Choice(id: removal.rawValue, title: removal.title, count: rows.filter { removal.matches($0, accounts: accounts) }.count, isOn: filter.deleted.contains(removal)) { flip(\.deleted, removal) }
            }
        case .flag:
            return SessionFlag.allCases.filter { $0 != .inParent }.map { flag in
                Choice(id: flag.rawValue, title: flag.title, count: rows.filter(flag.matches).count, isOn: filter.flags.contains(flag)) { flip(\.flags, flag) }
            }
        }
    }

    private func label(_ field: Field) -> String {
        switch field {
        case .sort: return say("Sort by", "Sırala")
        case .group: return say("Group by", "Grupla")
        case .originAccount: return say("Origin account", "İlk hesap")
        case .originHost: return say("Origin Mac", "İlk Mac")
        case .lastHost: return say("Last used on", "Son devam eden Mac")
        case .period: return say("Last active", "Son etkinlik")
        case .pin: return say("Pin", "Pin")
        case .archive: return say("Archive", "Arşiv")
        case .removal: return say("Deleted", "Silinme")
        case .flag: return say("More", "Diğer")
        }
    }

    private func single(_ field: Field) -> Bool {
        field == .sort || field == .group
    }

    private func line<Control: View>(_ title: String, @ViewBuilder _ control: () -> Control) -> some View {
        HStack(spacing: 9) {
            Text(title + ":").lineLimit(1).minimumScaleFactor(0.85).frame(width: Self.labelWidth, alignment: .trailing)
            control().frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 31)
    }

    private func popUp(_ field: Field) -> some View {
        let items = choices(field)
        let chosen = items.filter(\.isOn)
        let text = single(field) ? (chosen.first?.title ?? "") : chosen.isEmpty ? say("All", "Tümü") : chosen.count == 1 ? chosen[0].title : say("\(chosen.count) selected", "\(chosen.count) seçili")
        return line(label(field)) {
            Button {
                list = list == field ? nil : field
            } label: {
                PopUpField(text: text, isOpen: list == field, isSet: !single(field) && !chosen.isEmpty)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label(field)): \(text)")
            .spot("field:" + field.rawValue, $spots)
        }
    }

    private var rule: some View {
        Hairline(tint: Palette.frame).padding(.vertical, 9)
    }

    private var filterBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            line(say("Show", "Göster")) {
                Segments(items: Scope.allCases.map { .init(value: $0, title: $0.title, help: $0.help) }, selection: scope, height: 22, inset: 9) { model.sessionScope = $0 }
            }
            popUp(.sort)
            line(say("Order", "Yön")) {
                Segments(items: [false, true].map { .init(value: $0, title: model.sessionSort.direction($0)) }, selection: model.sessionAscending, height: 22, inset: 9) { model.sessionAscending = $0 }
            }
            popUp(.group)
            rule
            ForEach([Field.originAccount, .originHost, .lastHost, .period, .pin, .archive, .removal, .flag], id: \.self) { popUp($0) }
            rule
            HStack(alignment: .top, spacing: 9) {
                Text(say("Columns", "Sütunlar") + ":").frame(width: Self.labelWidth, alignment: .trailing).padding(.top, 4)
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 0) {
                    ForEach(SessionColumn.allCases) { column in
                        Toggle(column.title, isOn: Binding(get: { showing(column) }, set: { show in
                            if show { model.hiddenColumns.remove(column.rawValue) } else { model.hiddenColumns.insert(column.rawValue) }
                        }))
                        .toggleStyle(CheckStyle())
                        .frame(height: 25)
                    }
                }
            }
            rule
            HStack(spacing: 10) {
                Text(say("Several choices in one row match any of them; rows combine.", "Aynı satırda birden çok seçim: herhangi biri. Satırlar birlikte: hepsi."))
                    .font(.small).foregroundStyle(Palette.muted).lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(say("Clear", "Temizle"), action: clearFilters)
                    .buttonStyle(.push())
                    .disabled(chips.isEmpty)
                    .help(say("Remove every filter. Sorting, grouping and columns stay.", "Bütün filtreleri kaldırır; sıralama, gruplama ve sütunlar kalır."))
            }
        }
        .padding(EdgeInsets(top: 13, leading: 18, bottom: 13, trailing: 18))
    }

    private func filterPanel(_ frame: CGRect) -> some View {
        let button = spots["filter"] ?? CGRect(x: frame.maxX - 110, y: frame.minY + 12, width: 96, height: 28)
        let top = button.maxY - frame.minY + 9
        let left = max(8, frame.width - Self.panelWidth - 14)
        let limit = max(200, frame.height - top - 12)
        return ScrollView {
            filterBody.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: Self.panelWidth, height: min(panelHeight, limit))
        .background { PanelPlate() }
        .overlay(alignment: .topLeading) {
            Pointer().fill(Palette.panel)
                .overlay { Pointer().stroke(Palette.rim, lineWidth: 1) }
                .frame(width: 16, height: 8)
                .offset(x: min(Self.panelWidth - 30, max(14, button.midX - frame.minX - left - 8)), y: -7)
        }
        .spot("panel", $spots)
        .offset(x: left, y: top)
    }

    private func dropDown(_ field: Field, _ frame: CGRect) -> some View {
        let items = choices(field)
        let anchor = spots["field:" + field.rawValue] ?? .zero
        let width = max(anchor.width, 300)
        let height = min(CGFloat(items.count) * 24 + 10, max(120, frame.height - 24))
        let below = anchor.maxY - frame.minY + 3
        let top = below + height + 8 > frame.height ? max(8, anchor.minY - frame.minY - height - 3) : below
        return ScrollView {
            VStack(spacing: 0) {
                ForEach(items) { item in
                    Hovering { lit in
                        Button {
                            item.toggle()
                            if single(field) { list = nil }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).opacity(item.isOn ? 1 : 0).frame(width: 12)
                                if let account = item.account { mark(account, size: 16) }
                                Text(item.title).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                if let count = item.count {
                                    Text(Texts.count(count)).font(.note).monospacedDigit().foregroundStyle(lit ? Color.white.opacity(0.85) : Palette.muted)
                                }
                            }
                            .foregroundStyle(lit ? Color.white : Palette.ink)
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(lit ? Palette.accent : Color.clear, in: .rect(cornerRadius: 5, style: .continuous))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.title + (item.count.map { ", \($0)" } ?? ""))
                        .accessibilityAddTraits(item.isOn ? .isSelected : [])
                    }
                }
            }
            .padding(5)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: width, height: height)
        .background { PanelPlate(radius: 8, lift: 0.22) }
        .spot("list", $spots)
        .offset(x: min(max(8, anchor.maxX - frame.minX - width), max(8, frame.width - width - 8)), y: top)
    }

    private func menuCard<Content: View>(_ title: String, note: String = "", width: CGFloat = 286, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.smallStrong).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 5)
            content()
            if !note.isEmpty {
                Text(note).font(.small).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.top, 5)
                    .padding(.bottom, 2)
            }
        }
        .padding(5)
        .frame(width: width, alignment: .leading)
        .background { PanelPlate(radius: 8, lift: 0.22) }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { menuSize = $0 }
    }

    private var menuRule: some View {
        Hairline(tint: Palette.frame).padding(.vertical, 4).padding(.horizontal, 8)
    }

    private func accountMenu(_ account: Account, _ shown: [SessionRow], _ frame: CGRect) -> some View {
        let anchor = spots[account.id] ?? .zero
        let absent = missing(account.id, shown)
        let presence = model.sessionFilter.accounts[account.id]
        let pick = { (value: SessionPresence?) in
            model.sessionFilter.accounts[account.id] = value
            panel = nil
        }
        return menuCard(account.title, note: account.isOpen ? say("Claude is signed in to this account.", "Claude şu an bu hesapla açık.") : "", width: 300) {
            MenuRow(title: absent.isEmpty ? say("All listed sessions are in this account", "Listedekilerin hepsi bu hesapta açık")
                    : say("Add all \(absent.count) listed sessions", "Listedeki \(absent.count) oturumun hepsini aç"),
                    symbol: "plus.square.on.square", enabled: !absent.isEmpty && !locked) {
                absent.forEach { set($0, account.id, true, family: false) }
                panel = nil
            }
            .help(say("Marks every listed session to be added to \(account.title)", "Listede görünen bütün oturumları \(account.title) hesabına ekler")
                  + (model.sessionShelf == .deleted ? "" : say("; deleted ones are skipped", "; silinmiş olanları eklemez")))
            menuRule
            MenuRow(title: say("Show sessions in this account", "Bu hesapta açık olanları göster"), checked: presence == .on) { pick(.on) }
            MenuRow(title: say("Show sessions not in this account", "Bu hesapta kapalı olanları göster"), checked: presence == .off) { pick(.off) }
            MenuRow(title: say("Show all, highlight this column", "Tümünü göster, bu sütunu vurgula"), checked: presence == .all) { pick(.all) }
            MenuRow(title: say("No filter", "Filtre yok"), checked: presence == nil) { pick(nil) }
        }
        .spot("panel", $spots)
        .offset(x: min(max(8, anchor.midX - frame.minX - 150), max(8, frame.width - 308)), y: anchor.maxY - frame.minY + 2)
    }

    private func moveItems(_ ids: Set<String>, _ moves: SessionMoves) -> some View {
        ForEach([SessionShelf.active, .archived, .deleted]) { shelf in
            let hit = moves.affected(ids, to: shelf)
            if !hit.picked.isEmpty {
                let name = shelf == .active ? say("Move to Active", "Aktif'e gönder") : shelf == .archived ? say("Move to Archived", "Arşivlenen'e gönder") : say("Move to Deleted", "Silinen'e gönder")
                let along = hit.along.isEmpty ? "" : say(" · with \(Texts.many(hit.along.count, "sub-session", "sub-sessions"))", " · \(hit.along.count) alt oturumuyla")
                MenuRow(title: name + (hit.picked.count < ids.count ? " (\(hit.picked.count))" : "") + along,
                        symbol: shelf == .active ? "tray.and.arrow.up" : shelf.icon, tint: shelf == .deleted ? Palette.red : Palette.ink, enabled: !locked) {
                    change { $0.send(ids, to: shelf) }
                    panel = nil
                }
            }
        }
    }

    @ViewBuilder
    private func keepItems(_ rows: [SessionRow], _ bulk: Bool) -> some View {
        let own = rows.filter { !model.keptMarks.isDisjoint(with: KeptHere.names($0)) }
        let free = rows.filter { !$0.keptHere }
        let folder = bulk ? "" : rows.first?.folder ?? ""
        let help = say("New messages are neither pushed nor pulled on this Mac. What is already in the repository stays there.",
                       "Yeni mesajları bu Mac'ten gönderilmez, bu Mac'e indirilmez. Repoda olan yerinde kalır.")
        let keep = { (names: Set<String>, kept: Bool) in
            model.keep(names, kept)
            panel = nil
        }
        if !free.isEmpty {
            MenuRow(title: say("Don't Sync", "Bunu eşitleme") + (free.count < rows.count ? " (\(free.count))" : ""), symbol: "nosign", enabled: !locked) {
                keep(free.reduce(into: []) { $0.formUnion(KeptHere.names($1)) }, true)
            }
            .help(help)
        }
        if !free.isEmpty, !folder.isEmpty {
            MenuRow(title: say("Don't Sync This Folder", "Klasörünü eşitleme"), symbol: "folder.badge.minus", enabled: !locked) { keep([folder], true) }
                .help((folder as NSString).abbreviatingWithTildeInPath + "\n" + say("Its other sessions, and the ones you open there later, aren't synced either.",
                                                                                 "İçindeki öteki oturumlar ve orada sonradan açacaklarınız da eşitlenmez.") + "\n" + help)
        }
        if !own.isEmpty {
            MenuRow(title: say("Sync Again", "Yeniden eşitle") + (own.count < rows.count ? " (\(own.count))" : ""), symbol: "arrow.triangle.2.circlepath", enabled: !locked) {
                keep(own.reduce(into: []) { $0.formUnion(KeptHere.names($1)) }, false)
            }
        }
        if !bulk, let marked = KeptHere(paths: model.paths).folder(of: folder, model.keptMarks) {
            MenuRow(title: say("Sync This Folder Again", "Klasörünü yeniden eşitle"), symbol: "folder.badge.plus", enabled: !locked) { keep([marked], false) }
                .help((marked as NSString).abbreviatingWithTildeInPath)
        } else if own.isEmpty, free.isEmpty {
            MenuRow(title: say("Not synced, like its parent session", "Üst oturumu gibi eşitlenmiyor"), symbol: "nosign", enabled: false) {}
        }
    }

    private func rowMenu(_ menu: RowMenu, _ frame: CGRect) -> some View {
        let rows = menu.bulk ? listed.filter { picked.contains($0.id) } : listed.filter { $0.id == menu.row } + (listed.contains { $0.id == menu.row } ? [] : model.rows.filter { $0.id == menu.row })
        let moves = moves
        let ids = Set(rows.map(\.id))
        let doomed = moves.purgeable(ids)
        let changed = rows.contains(where: moves.changed)
        let part = doomed.count < rows.count ? " (\(doomed.count))" : ""
        return menuCard(menu.bulk ? say("\(rows.count) sessions selected", "\(rows.count) oturum seçili") : rows.first?.title ?? "",
                        note: say("Moves are written when you press Apply.", "Gönderme, Uygula'ya basınca yazılır.")) {
            if !menu.bulk {
                MenuRow(title: say("Show Details", "Ayrıntıları göster"), symbol: "info.circle") {
                    panel = nil
                    model.openedSession = menu.row
                }
                menuRule
            }
            moveItems(ids, moves)
            if [SessionShelf.active, .archived, .deleted].contains(where: { !moves.affected(ids, to: $0).picked.isEmpty }) { menuRule }
            keepItems(rows, menu.bulk)
            if !doomed.isEmpty {
                menuRule
                MenuRow(title: say("Delete from Disk…", "Diskten sil…") + part, symbol: "externaldrive.badge.minus", tint: Palette.red, enabled: !locked) {
                    panel = nil
                    asking = PurgeAsk(rows: doomed, skipped: rows.count - doomed.count, scope: .disk)
                }
                MenuRow(title: say("Delete Everywhere…", "Her yerden sil…") + part, symbol: "trash.slash", tint: Palette.red, enabled: !locked) {
                    panel = nil
                    asking = PurgeAsk(rows: doomed, skipped: rows.count - doomed.count, scope: .all)
                }
            }
            if changed || menu.bulk { menuRule }
            if changed {
                MenuRow(title: menu.bulk ? say("Undo Changes on Selected", "Seçilenlerdeki değişikliği geri al") : say("Undo Changes on This Row", "Bu satırdaki değişikliği geri al"), symbol: "arrow.counterclockwise") {
                    change { $0.undo(ids) }
                    panel = nil
                }
            }
            if menu.bulk {
                MenuRow(title: say("Clear Selection", "Seçimi kaldır"), symbol: "xmark.circle") {
                    picked = []
                    panel = nil
                }
            }
        }
        .spot("panel", $spots)
        .offset(x: max(8, min(menu.point.x - frame.minX, frame.width - menuSize.width - 8)),
                y: max(8, min(menu.point.y - frame.minY, frame.height - menuSize.height - 8)))
    }

    static let statusWidth: CGFloat = 460
    static let statusHeight: CGFloat = 44

    private var statusNotes: [String] {
        var lines: [String] = []
        if let forecast = model.forecast, !forecast.isEmpty {
            lines.append(say("What happens to each session is shown on its row.", "Hangi oturumda ne olacağı satırlardaki rozetlerde yazar."))
        }
        switch model.remoteLook {
        case .ahead(let host, let at)?:
            lines.append(say("\(Place.title) has changes this Mac hasn't pulled. The list shows this Mac and updates after the sync.", "\(Place.on.headed) bu Mac'e inmemiş değişiklik var. Tablo bu Mac'tekini gösterir, eşitlemeden sonra güncellenir."))
            if let host { lines.append(say("Last pushed by \(host)", "Son gönderen: \(host)") + (at.map { ", \(Texts.clock($0))" } ?? "")) }
        case .failed(let reason)?:
            lines.append(reason)
        default:
            break
        }
        return lines
    }

    private func toggleStatus() {
        panel = panel == .status ? nil : .status
    }

    func takeStatusRequest() {
        guard model.statusRequested else { return }
        model.statusRequested = false
        panel = .status
    }

    private var chevron: some View {
        Image(systemName: "chevron.up").font(.system(size: 8.5, weight: .bold)).rotationEffect(.degrees(panel == .status ? 180 : 0))
    }

    var statusBar: some View {
        let symbol = StatusText.symbol(model)
        let line = StatusText.line(model)
        let attention = AttentionBlock(model: model)
        let notices = attention.count
        let share = model.progress.flatMap(StatusText.fraction)
        return HStack(spacing: 12) {
            Button(action: toggleStatus) {
                HStack(spacing: 9) {
                    Image(systemName: symbol.name)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(symbol.color)
                        .symbolEffect(.rotate, isActive: model.isSyncing || model.busy != nil || symbol.name == "arrow.triangle.2.circlepath" && model.checking)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 22, height: 22)
                        .background(symbol.fill, in: .circle)
                    Text(StatusText.headline(model)).font(.strong).lineLimit(1).layoutPriority(2)
                    if !line.alert.isEmpty {
                        Text(line.alert).font(.note.weight(.medium)).foregroundStyle(Palette.amber).lineLimit(1).layoutPriority(1)
                    }
                    if !line.pieces.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            ForEach((1...line.pieces.count).reversed(), id: \.self) { count in
                                Text(line.pieces.prefix(count).joined(separator: " · ")).lineLimit(1).fixedSize()
                            }
                            Text(line.pieces[0]).lineLimit(1).truncationMode(.tail).frame(minWidth: 120, idealWidth: 120, maxWidth: .infinity, alignment: .leading)
                            Color.clear.frame(width: 0, height: 1)
                        }
                        .font(.note)
                        .monospacedDigit()
                        .foregroundStyle(line.tint)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 3) {
                            Text(say("Details", "Ayrıntı"))
                            chevron
                        }
                        .fixedSize()
                        chevron
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.accentInk)
                    .layoutPriority(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(([StatusText.headline(model)] + (line.alert.isEmpty ? [] : [line.alert]) + line.pieces).joined(separator: "\n") + "\n\n"
                  + say("Click for the sync status, notices, accounts and what changed in the last sync", "Eşitleme durumu, uyarılar, hesaplar ve son eşitlemede değişenler için tıklayın"))
            .spot("status", $spots)
            Spacer(minLength: 0)
            if model.progress != nil {
                Meter(value: share).frame(width: 120)
                Text(share.map { say("\(Int(($0 * 100).rounded(.down)))%", "%\(Int(($0 * 100).rounded(.down)))") } ?? "")
                    .font(.strong).monospacedDigit().contentTransition(.numericText()).frame(minWidth: 36, alignment: .trailing)
            } else if notices > 0 {
                Button(action: toggleStatus) {
                    HStack(spacing: 5) {
                        Image(systemName: attention.mark.symbol).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(attention.mark.tint)
                        Text(say(Texts.many(notices, "notice", "notices"), "\(notices) uyarı"))
                    }
                }
                .buttonStyle(.quiet(Palette.soft))
                .fixedSize()
                .help(say("Show the notices", "Uyarıları göster"))
            }
            HStack(spacing: 8) {
                CheckButton(model: model, height: 26)
                if model.progress != nil {
                    StopButton(model: model, height: 26)
                } else {
                    SyncButton(model: model, primary: true, height: 26)
                }
            }
            .fixedSize()
            .layoutPriority(4)
        }
        .padding(.horizontal, 14)
        .frame(height: Self.statusHeight)
        .backed(Palette.bar)
        .overlay(alignment: .top) { Hairline(tint: Palette.edge) }
    }

    private func statusPanel(_ frame: CGRect) -> some View {
        let anchor = spots["status"] ?? CGRect(x: frame.minX, y: frame.maxY - Self.statusHeight, width: 0, height: Self.statusHeight)
        let lift = max(8, frame.maxY - anchor.midY + Self.statusHeight / 2 + 6)
        let notes = statusNotes
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Block(rowHeight: 56) {
                    StatusHero(model: model, compact: true).padding(.vertical, 11)
                }
                if !notes.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(notes, id: \.self) { line in
                            Text(line).font(.note).monospacedDigit().foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                if AttentionBlock(model: model).isVisible {
                    AttentionBlock(model: model)
                }
                AccountList(model: model, compact: true, title: say("Accounts", "Hesaplar"))
                if let report = model.report, !ChangedSessions.moved(report).isEmpty {
                    ChangedSessions(report: report)
                }
            }
            .padding(14)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { statusTall = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: min(Self.statusWidth, frame.width - 20), height: min(statusTall, max(220, frame.height - lift - 98)))
        .background { PanelPlate(lift: 0.22) }
        .spot("panel", $spots)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.leading, 10)
        .padding(.bottom, lift)
    }

    private func dismiss() {
        list = nil
        panel = nil
    }

    private func outside() {
        if list != nil { list = nil } else { panel = nil }
    }

    func layers(_ shown: [SessionRow]) -> some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            ZStack(alignment: .topLeading) {
                if let panel {
                    Color.black.opacity(0.001)
                        .contentShape(.rect)
                        .onTapGesture(perform: dismiss)
                        .background(OutsideClick(inside: [list == nil ? spots["panel"] : spots["list"]].compactMap { $0 }, action: outside))
                    switch panel {
                    case .filter:
                        filterPanel(frame)
                    case .status:
                        statusPanel(frame)
                    case .account(let id):
                        if let account = model.accounts.first(where: { $0.id == id }) { accountMenu(account, shown, frame) }
                    case .row(let menu):
                        rowMenu(menu, frame)
                    }
                }
                if let list, panel == .filter {
                    Color.black.opacity(0.001)
                        .contentShape(.rect)
                        .onTapGesture { self.list = nil }
                    dropDown(list, frame)
                }
            }
        }
        .overlay { purgeLayer }
    }

    @ViewBuilder
    private var purgeLayer: some View {
        if let asking {
            let many = asking.rows.count > 1
            ZStack {
                Color.black.opacity(0.22)
                    .contentShape(.rect)
                    .onTapGesture { self.asking = nil }
                VStack(alignment: .leading, spacing: 10) {
                    Label(asking.scope == .disk
                          ? (many ? say("Delete \(asking.rows.count) sessions from disk?", "\(asking.rows.count) oturum diskten silinsin mi?") : say("Delete from disk?", "Diskten silinsin mi?"))
                          : (many ? say("Delete \(asking.rows.count) sessions everywhere?", "\(asking.rows.count) oturum her yerden silinsin mi?") : say("Delete everywhere?", "Her yerden silinsin mi?")),
                          systemImage: asking.scope == .disk ? "externaldrive.badge.minus" : "trash.slash")
                        .font(.headline)
                        .foregroundStyle(Palette.red)
                    if !many, let row = asking.rows.first { Text("“\(row.title)”").font(.strong).lineLimit(2) }
                    Text(asking.scope == .disk
                         ? say("The files are deleted from all your Macs. They stay on GitHub.", "Dosyalar bütün Mac'lerden silinir, GitHub'da kalır.")
                         : say("The files are deleted from all your Macs and from GitHub. This can't be undone.", "Dosyalar bütün Mac'lerden ve GitHub'dan silinir. Geri getirilemez."))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if asking.skipped > 0 {
                        Text(say("\(Texts.sessions(asking.skipped)) of your selection are left out because they aren't deleted or have pending changes.",
                                 "Seçtiklerinizden \(asking.skipped) oturum silinmiş durumda olmadığı ya da bekleyen değişikliği olduğu için buna girmiyor."))
                            .font(.note).foregroundStyle(Palette.amber).fixedSize(horizontal: false, vertical: true)
                    }
                    if many {
                        purgeList(asking)
                    } else if asking.scope == .all, let row = asking.rows.first {
                        holdingNote(holdings[row.id] ?? .checking)
                    }
                    HStack(spacing: 8) {
                        if many {
                            let total = Texts.size(asking.rows.reduce(Int64(0)) { $0 + ($1.size ?? 0) })
                            Text(say("\(total) on this Mac", "Bu Mac'te toplam \(total)")).font(.note).foregroundStyle(Palette.muted)
                        }
                        Spacer(minLength: 0)
                        Button(say("Cancel", "Vazgeç")) { self.asking = nil }.buttonStyle(.push(height: 28))
                        Button(many ? say("Delete \(asking.rows.count) Sessions", "\(asking.rows.count) oturumu sil") : say("Delete", "Sil")) {
                            model.purge(asking.rows, scope: asking.scope)
                            picked.subtract(asking.rows.map(\.id))
                            self.asking = nil
                        }
                        .buttonStyle(.push(.danger, height: 28))
                    }
                    .padding(.top, 4)
                }
                .padding(18)
                .frame(width: many ? 540 : 400, alignment: .leading)
                .background { PanelPlate() }
            }
            .task(id: asking.rows.map(\.id)) {
                holdings = [:]
                guard asking.scope == .all else { return }
                let paths = model.paths
                let ids = asking.rows.map(\.id)
                let found = await Task.detached(priority: .userInitiated) {
                    ContainmentScan(paths: paths, layout: Layout(paths: paths)).holdings(ids)
                }.value
                if !Task.isCancelled { holdings = found }
            }
        }
    }

    private func purgeList(_ asking: PurgeAsk) -> some View {
        let found = asking.rows.compactMap { holdings[$0.id] }
        let copies = found.filter { if case .held(_, 0) = $0 { true } else { false } }.count
        return VStack(alignment: .leading, spacing: 6) {
            if asking.scope == .all {
                Text(found.count < asking.rows.count ? say("Checking whether their messages are in other sessions too…", "Mesajları başka oturumlarda da var mı diye bakılıyor…")
                     : copies == found.count ? say("All of their messages are also in sessions you aren't deleting.", "Hepsinin bütün mesajları silmediğiniz başka oturumlarda da var.")
                     : say("Fully in another session: \(copies) · Has something only here: \(found.count - copies)", "Tamamı başka oturumda da olan: \(copies) · Yalnız burada bir şeyi olan: \(found.count - copies)"))
                    .font(.note.weight(.medium))
                    .foregroundStyle(found.count < asking.rows.count ? Palette.muted : copies == found.count ? Palette.greenInk : Palette.amber)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(asking.rows) { row in
                        HStack(spacing: 8) {
                            if asking.scope == .all { holdingMark(holdings[row.id] ?? .checking) }
                            Text(row.title).font(.note).lineLimit(1)
                            Spacer(minLength: 8)
                            if asking.scope == .all {
                                Text(holdingWords(holdings[row.id] ?? .checking)).font(.small).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        .frame(height: 25)
                        .help(row.title)
                        Hairline()
                    }
                }
            }
            .frame(height: min(220, CGFloat(asking.rows.count) * 26))
        }
    }

    private func holdingMark(_ holding: Holding) -> some View {
        let look: (String, Color) = switch holding {
        case .checking: ("hourglass", Palette.muted)
        case .held(_, 0): ("doc.on.doc.fill", Palette.green)
        case .held: ("doc.on.doc", Palette.amber)
        case .together, .alone: ("exclamationmark.triangle.fill", Palette.amber)
        }
        return Image(systemName: look.0).font(.system(size: 10, weight: .medium)).foregroundStyle(look.1).frame(width: 14)
    }

    private func holdingWords(_ holding: Holding) -> String {
        switch holding {
        case .checking: return ""
        case .held(let title, 0): return say("fully in “\(title)”", "tamamı “\(title)” içinde")
        case .held(_, let count): return say("\(Texts.many(count, "side file", "side files")) only here", "\(count) yan dosyası yalnız burada")
        case .together(let title): return say("only in “\(title)”, which you're also deleting", "yalnız yine sildiğiniz “\(title)” içinde var")
        case .alone: return say("not in any other session", "başka oturumda yok")
        }
    }

    private func holdingNote(_ holding: Holding) -> some View {
        Group {
            switch holding {
            case .checking:
                Label(say("Checking whether its messages are in another session too…", "Mesajları başka bir oturumda da var mı diye bakılıyor…"), systemImage: "hourglass").foregroundStyle(Palette.muted)
            case .held(let title, 0):
                Label(say("All of its messages and side files are also in “\(title)”.", "Bütün mesajları ve yan dosyaları “\(title)” oturumunda da var."), systemImage: "doc.on.doc.fill").foregroundStyle(Palette.greenInk)
            case .held(let title, let count):
                Label(say("All of its messages are also in “\(title)”, but \(Texts.many(count, "side file exists", "side files exist")) only here (sub-agent transcripts, tool output or file backups).",
                          "Bütün mesajları “\(title)” oturumunda da var, ama \(count) yan dosyası (alt ajan dökümü, araç çıktısı ya da dosya yedeği) yalnız burada."),
                      systemImage: "doc.on.doc").foregroundStyle(Palette.amber)
            case .together, .alone:
                Label(say("Careful: no other session contains all of this session's messages.", "Dikkat: bu oturumun bütün mesajlarını içeren başka bir oturum yok."), systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.amber)
            }
        }
        .font(.note)
        .fixedSize(horizontal: false, vertical: true)
    }
}
