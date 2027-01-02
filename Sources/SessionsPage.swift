import SwiftUI

struct SessionCell: Hashable {
    var row: String
    var account: String
}

enum SessionScope: String, CaseIterable, Identifiable {
    case all
    case changing
    case partial

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return say("All", "Tümü")
        case .changing: return say("Out of sync", "Değişecekler")
        case .partial: return say("Partial", "Farkı olanlar")
        }
    }

    var help: String {
        switch self {
        case .all: return say("Every session", "Bütün oturumlar")
        case .changing: return say("Sessions the next sync will change", "Eşitleyince değişecek oturumlar")
        case .partial: return say("Sessions that aren't in every account", "Bütün hesaplarda açık olmayan oturumlar")
        }
    }
}

struct SessionsPage: View {
    typealias Cell = SessionCell
    typealias Scope = SessionScope

    struct RowMenu: Equatable {
        var row: String
        var point: CGPoint
        var bulk = false
    }

    struct PurgeAsk {
        var rows: [SessionRow]
        var skipped = 0
        var scope: PurgeScope
    }

    enum Panel: Equatable {
        case filter
        case status
        case account(String)
        case row(RowMenu)
    }

    enum Field: String {
        case sort, group, originAccount, originHost, lastHost, period, pin, archive, removal, flag
    }

    struct Badge {
        enum Kind { case down, up, both, fork, coming, fresh, waiting, busy, sleeping, folder, kept }
        var kind: Kind
        var icon: String
        var text: String
        var tint: Color
        var soft: Color
    }

    struct Bucket: Identifiable {
        var id: String
        var title: String
        var detail: String
        var icon: String
        var account: String?
        var count = 0
        var size: Int64 = 0
        var on: [String: Int] = [:]
    }

    enum Item: Identifiable {
        case group(Bucket)
        case row(SessionRow)

        var id: String {
            switch self {
            case .group(let bucket): return "grup:" + bucket.id
            case .row(let row): return row.id
            }
        }
    }

    static let gutter: CGFloat = 28
    static let rowHeight: CGFloat = 30
    static let headerHeight: CGFloat = 30

    @ObservedObject var model: AppModel
    @Binding var page: Page

    @State var picked: Set<String> = []
    @State var anchor: String?
    @State var panel: Panel?
    @State var list: Field?
    @State var asking: PurgeAsk?
    @State var holdings: [String: Holding] = [:]
    @State var spots: [String: CGRect] = [:]
    @State var panelHeight: CGFloat = 560
    @State var statusTall: CGFloat = 320
    @State var menuSize = CGSize(width: 286, height: 220)
    @State private var rowsWidth: CGFloat = 0
    @State private var dragged: ColumnPlan?
    @FocusState private var finding: Bool

    var search: String { model.sessionSearch }
    var scope: Scope { model.sessionScope }
    var pending: [Cell: Bool] { model.pending }
    var known: Set<String> { Set(model.accounts.map(\.id)) }

    var locked: Bool {
        model.busy != nil || model.isSyncing
    }

    var waits: Bool {
        !pending.isEmpty || !model.pendingArchive.isEmpty
    }

    var arranger: SessionArranger {
        SessionArranger(rows: model.rows, accounts: model.accounts.map(\.id),
                        titles: Dictionary(model.accounts.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first }),
                        scope: scope, shelf: model.sessionShelf, search: search, filter: model.sessionFilter, grouping: model.sessionGrouping,
                        sort: model.sessionSort, ascending: model.sessionAscending, collapsed: model.collapsed,
                        collapsedGroups: model.collapsedGroups, changing: { badge($0).map { $0.kind != .kept } ?? false }, effective: effective)
    }

    var visible: [SessionRow] {
        arranger.matched().rows
    }

    var filtering: Bool {
        arranger.filtering
    }

    var moves: SessionMoves {
        SessionMoves(accounts: model.accounts.map(\.id), rows: visible, pending: pending, archive: model.pendingArchive)
    }

    var listed: [SessionRow] {
        let arranged = arrange()
        return arranged.rows.filter { !arranged.context.contains($0.id) }
    }

    func change(_ work: (inout SessionMoves) -> Void) {
        var copy = moves
        work(&copy)
        model.pending = copy.pending
        model.pendingArchive = copy.archive
    }

    func effective(_ row: SessionRow) -> SessionRow {
        SessionMoves(accounts: model.accounts.map(\.id), pending: pending, archive: model.pendingArchive).effective(row)
    }

    func address(_ account: String) -> String {
        model.title(of: account)
    }

    func showing(_ column: SessionColumn) -> Bool {
        !model.hiddenColumns.contains(column.rawValue)
    }

    private var columns: [SessionColumn] {
        SessionColumn.allCases.filter(showing)
    }

    func wanted(_ row: SessionRow, _ account: String) -> Bool {
        pending[Cell(row: row.id, account: account)] ?? row.on.contains(account)
    }

    func set(_ row: SessionRow, _ account: String, _ value: Bool, family: Bool = true) {
        for member in family ? Assigner.family(of: row.id, in: visible, account: account) : [row] {
            model.pending[Cell(row: member.id, account: account)] = value == member.on.contains(account) ? nil : value
        }
    }

    func missing(_ account: String, _ shown: [SessionRow]) -> [SessionRow] {
        let accounts = known
        return shown.filter { !wanted($0, account) && (model.sessionShelf == .deleted || !SessionShelf.gone(effective($0), accounts: accounts)) }
    }

    private static var keys: NSEvent.ModifierFlags {
        NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
    }

    private func pick(_ row: SessionRow, range: Bool) {
        let shown = listed
        if range, let anchor, let from = shown.firstIndex(where: { $0.id == anchor }), let to = shown.firstIndex(where: { $0.id == row.id }) {
            picked.formUnion(shown[min(from, to)...max(from, to)].map(\.id))
        } else if picked.remove(row.id) == nil {
            picked.insert(row.id)
        }
        anchor = row.id
    }

    private func pickAll(_ shown: [SessionRow]) {
        let ids = Set(shown.map(\.id))
        if ids.isSubset(of: picked) { picked.subtract(ids) } else { picked.formUnion(ids) }
    }

    func undoAll() {
        model.pending = [:]
        model.pendingArchive = [:]
        model.assignProblem = nil
    }

    private func escape() {
        if asking != nil {
            asking = nil
        } else if list != nil {
            list = nil
        } else if panel != nil {
            panel = nil
        } else if waits && !locked {
            undoAll()
        } else {
            picked = []
        }
    }

    var body: some View {
        if let opened = model.openedSession, let row = model.rows.first(where: { $0.id == opened }) {
            SessionDetailPage(model: model, page: $page, row: row, sync: badge(row)?.text)
        } else {
            table
        }
    }

    private var table: some View {
        let arranged = arrange()
        let shown = arranged.rows.filter { !arranged.context.contains($0.id) }
        let below = SessionArranger.below(arranger.matched())
        let fits = fits(arranged.items, arranged.rows, shown)
        return WindowFrame(subtitle: subtitle(shown.count)) {
            settingsButton
        } content: {
            GeometryReader { proxy in
            let plan = plan(proxy.size.width, fits)
            VStack(spacing: 0) {
                shelfBar
                if !chips.isEmpty { chipBar }
                setup
                VStack(spacing: 0) {
                    header(shown, plan)
                    Hairline(tint: Palette.edge)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(arranged.items.enumerated()), id: \.element.id) { position, item in
                                switch item {
                                case .group(let bucket):
                                    groupLine(bucket, plan)
                                case .row(let row):
                                    line(row, below[row.id] ?? 0, arranged.context.contains(row.id), position.isMultiple(of: 2), plan)
                                }
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowsWidth = $0 }
                    }
                    .overlay {
                        if arranged.items.isEmpty { empty }
                    }
                    Hairline(tint: Palette.edge)
                    footer(shown, plan)
                }
                .overlay(alignment: .topLeading) { highlights(plan) }
                .frame(width: proxy.size.width, alignment: .leading)
                .clipped()
                .backed(Palette.card)
                bar
                statusBar
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            }
        }
        .background {
            Button(say("Select All", "Hepsini seç")) { pickAll(shown) }
                .keyboardShortcut("a")
                .disabled(finding && !search.isEmpty)
                .opacity(0)
                .accessibilityHidden(true)
            Button(say("Cancel", "Vazgeç"), action: escape)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .overlay { layers(shown) }
        .onAppear { takeStatusRequest() }
        .onChange(of: model.statusRequested) { takeStatusRequest() }
        .animation(.smooth(duration: 0.2), value: pending)
        .animation(.smooth(duration: 0.25), value: model.checking)
    }

    private func subtitle(_ shown: Int) -> String {
        guard model.rowsLoaded else { return say("Loading sessions…", "Oturumlar yükleniyor…") }
        if scope == .all && search.isEmpty && model.sessionFilter.isEmpty {
            return Texts.sessions(model.rows.count) + " · " + say(Texts.many(model.accounts.count, "account", "accounts"), "\(model.accounts.count) hesap")
        }
        return say("\(Texts.count(shown)) of \(Texts.sessions(model.rows.count))", "\(Texts.count(shown)) / \(Texts.sessions(model.rows.count))")
    }

    private var finder: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.muted)
            TextField(say("Search by name or folder", "Ad ya da klasör ara"), text: $model.sessionSearch)
                .focused($finding)
                .frame(minWidth: 40)
            if !search.isEmpty {
                Button {
                    model.sessionSearch = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(Palette.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(say("Clear search", "Aramayı temizle"))
                .help(say("Clear search", "Aramayı temizle"))
            }
        }
        .modifier(FieldPlate(height: 24))
        .frame(minWidth: 100, maxWidth: 212)
    }

    private var settingsButton: some View {
        Button {
            page = .settings
        } label: {
            Image(systemName: Page.settings.icon).font(.system(size: 13, weight: .medium))
        }
        .buttonStyle(.push(height: 28, square: true))
        .accessibilityLabel(Page.settings.title)
        .help(Page.settings.title)
    }

    @ViewBuilder
    private var setup: some View {
        if model.settings.remote.isEmpty || model.repositoryNeedsChange {
            let fresh = model.settings.remote.isEmpty
            HStack(spacing: 9) {
                Image(systemName: fresh ? "info.circle.fill" : "exclamationmark.triangle.fill").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(fresh ? Palette.accentInk : Palette.amber)
                Text(fresh ? say("Connect a repo to start syncing your sessions", "Oturumları eşitlemek için önce repoyu kurun")
                     : say("The connected repo can't be used", "Bağlı repo kullanılamıyor")).lineLimit(1)
                Spacer(minLength: 8)
                Button(fresh ? say("Connect a Repo…", "Repoyu kur…") : say("Open Settings", "Ayarları aç")) { page = .settings }
                    .buttonStyle(.push(fresh ? .primary : .plain, height: 24))
            }
            .padding(.leading, 16)
            .padding(.trailing, 14)
            .frame(height: 40)
            .backed(fresh ? Palette.accentSoft : Palette.amberSoft)
            .overlay(alignment: .bottom) { Hairline(tint: Palette.edge) }
        }
    }

    private var filterButton: some View {
        let count = chips.count
        return Button {
            panel = panel == .filter ? nil : .filter
        } label: {
            Label(count > 0 ? say("Filter", "Filtrele") + " · \(count)" : say("Filter", "Filtrele"), systemImage: "line.3.horizontal.decrease")
        }
        .buttonStyle(.push(panel == .filter || count > 0 ? .primary : .plain, height: 24))
        .help(say("Filter, sort and group sessions, and choose columns", "Oturumları filtrele, sırala, grupla; sütunları seç"))
        .spot("filter", $spots)
    }

    private var shelfBar: some View {
        let arranger = arranger
        return HStack(spacing: 4) {
            ForEach(SessionShelf.allCases) { shelf in
                let on = model.sessionShelf == shelf
                Button {
                    model.sessionShelf = shelf
                } label: {
                    Text("\(shelf.title) \(Texts.count(arranger.count(shelf)))")
                        .font(.system(size: 12.5, weight: on ? .semibold : .medium)).monospacedDigit()
                        .foregroundStyle(on ? Palette.ink : Palette.muted)
                        .lineLimit(1)
                        .padding(.horizontal, 11)
                        .frame(height: 24)
                        .background(on ? Palette.chosen : Color.clear, in: .rect(cornerRadius: 6, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityAddTraits(on ? .isSelected : [])
                .help(shelf.help)
            }
            Spacer(minLength: 8)
            finder
            filterButton
        }
        .padding(.leading, 10)
        .padding(.trailing, 14)
        .frame(height: 36)
        .backed(Palette.panel)
        .overlay(alignment: .bottom) { Hairline(tint: Palette.edge) }
    }

    private var chipBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(chips) { chip in
                        Button(action: chip.remove) {
                            HStack(spacing: 5) {
                                Text(chip.title).lineLimit(1)
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            }
                            .font(.note)
                            .foregroundStyle(Palette.accentInk)
                            .padding(.horizontal, 9)
                            .frame(height: 21)
                            .background(Palette.accentSoft, in: .capsule)
                            .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .help(say("Remove this filter", "Bu filtreyi kaldır"))
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            Button(say("Clear Filters", "Filtreleri temizle"), action: clearFilters).buttonStyle(.quiet).fixedSize()
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .backed(Palette.panel)
        .overlay(alignment: .bottom) { Hairline(tint: Palette.edge) }
    }

    private static var measured: [String: CGFloat] = [:]

    private static let pad: CGFloat = 6

    private static func measure(_ text: String, size: CGFloat = 11.5, digits: Bool = false) -> CGFloat {
        let key = "\(size)\(digits ? "d" : "") \(text)"
        if let known = measured[key] { return known }
        let font = digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size, weight: .medium)
        let width = (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        measured[key] = width
        return width
    }

    private func fits(_ items: [Item], _ rows: [SessionRow], _ shown: [SessionRow]) -> [SessionColumn: CGFloat] {
        var widest: [SessionColumn: CGFloat] = [:]
        func take(_ column: SessionColumn, _ text: String, _ size: CGFloat) {
            widest[column] = max(widest[column] ?? 0, Self.measure(text, size: size, digits: true))
        }
        for row in rows {
            take(.turns, row.turns.map(Texts.count) ?? "–", 13)
            take(.size, row.size.map(Texts.size) ?? "–", 13)
            take(.day, Texts.recent(row.lastActivity), 13)
        }
        for case .group(let bucket) in items { take(.size, Texts.size(bucket.size), 12) }
        take(.size, Texts.size(shown.reduce(Int64(0)) { $0 + ($1.size ?? 0) }), 12)
        return widest
    }

    private static func lines(_ title: String) -> [String] {
        let pieces = title.split(separator: "@", maxSplits: 1).map(String.init)
        return pieces.count == 2 ? [pieces[0], "@" + pieces[1]] : [title]
    }


    private func plan(_ width: CGFloat, _ fits: [SessionColumn: CGFloat]) -> ColumnPlan {
        let scroller = rowsWidth > 0 && width > rowsWidth ? width - rowsWidth : 0
        let data = columns.map { column in
            let head = Self.measure(column.title) + (model.sessionSort == column.sort ? 11 : 0)
            let fit = max(head, fits[column] ?? 0) + Self.pad * 2 + 4
            return ColumnPlan.Column(id: column.rawValue, least: fit, ideal: fit)
        }
        let accounts = model.accounts.map { account in
            let lines = Self.lines(account.title)
            let wide = lines.map { Self.measure($0, size: lines.count == 2 ? 10 : 11.5) }.max() ?? 0
            return ColumnPlan.Column(id: account.id, least: 52, ideal: min(230, max(52, wide + (account.isOpen ? 27 : 16))))
        }
        let plan = ColumnPlan(total: max(0, width - scroller - Self.gutter), columns: data + accounts, chosen: model.columnWidths)
        if let dragged, dragged.columns == plan.columns { return dragged }
        return plan
    }

    private func divider(_ index: Int, _ plan: ColumnPlan) -> some View {
        let spot = Self.gutter + plan.widths[0..<index].reduce(0, +)
        return Rectangle().fill(Palette.rule).frame(width: 1, height: Self.headerHeight)
            .frame(width: 11, height: Self.headerHeight)
            .contentShape(.rect)
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { drag in
                    guard dragStart != nil || abs(drag.translation.width) >= 1 else { return }
                    let start = dragStart ?? plan
                    dragStart = start
                    dragged = start.dragged(divider: index, by: drag.translation.width)
                }
                .onEnded { _ in
                    if let dragged {
                        model.columnWidths.merge(dragged.chosen) { $1 }
                    } else if (NSApp.currentEvent?.clickCount ?? 1) >= 2 {
                        if index == 1 {
                            plan.columns.forEach { model.columnWidths[$0.id] = nil }
                        } else {
                            model.columnWidths[plan.columns[index - 1].id] = nil
                        }
                    }
                    dragged = nil
                    dragStart = nil
                })
            .help(index == 1 ? say("Drag to resize. Double-click to reset all column widths.", "Genişletmek için sürükleyin; çift tıklayınca bütün sütunlar ilk genişliğine döner")
                  : say("Drag to resize. Double-click to reset this column.", "Genişletmek için sürükleyin; çift tıklayınca sütun ilk genişliğine döner"))
            .offset(x: spot - 5.5)
    }

    @State private var dragStart: ColumnPlan?

    private func header(_ shown: [SessionRow], _ plan: ColumnPlan) -> some View {
        HStack(spacing: 0) {
            allPicker(shown).frame(width: Self.gutter)
            HStack(spacing: 3) {
                folding
                sortTitle(say("Session", "Oturum"), .title)
                Spacer(minLength: 0)
            }
            .frame(width: plan.width(ColumnPlan.title))
            ForEach(columns) { column in
                sortTitle(column.title, column.sort)
                    .padding(.horizontal, Self.pad)
                    .frame(width: plan.width(column.rawValue), alignment: column == .origin ? .center : column == .day ? .leading : .trailing)
            }
            ForEach(model.accounts) { account in
                heading(account, plan.width(account.id))
            }
            Spacer(minLength: 0)
        }
        .frame(height: Self.headerHeight)
        .overlay(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                ForEach(1..<max(2, plan.widths.count), id: \.self) { index in
                    if index < plan.widths.count { divider(index, plan) }
                }
            }
        }
    }

    private func allPicker(_ shown: [SessionRow]) -> some View {
        let count = shown.filter { picked.contains($0.id) }.count
        let full = count > 0 && count == shown.count
        let name = full ? say("Deselect all listed sessions", "Listedeki seçimi kaldır") : say("Select all listed sessions", "Listedekilerin hepsini seç")
        return Button {
            pickAll(shown)
        } label: {
            Image(systemName: full ? "checkmark.circle.fill" : count > 0 ? "minus.circle.fill" : "circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(count > 0 ? Palette.accentInk : Palette.faint)
                .frame(width: Self.gutter, height: Self.headerHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(shown.isEmpty)
        .accessibilityLabel(name)
        .help(name + " (⌘A)")
    }

    private var folding: some View {
        let heads = Set(SessionArranger.below(arranger.matched()).keys)
        let closed = !heads.isEmpty && heads.isSubset(of: model.collapsed)
        let name = closed ? say("Expand all sub-sessions", "Bütün alt oturumları göster") : say("Collapse all sub-sessions", "Bütün alt oturumları gizle")
        return Button {
            model.collapsed = closed ? model.collapsed.subtracting(heads) : model.collapsed.union(heads)
        } label: {
            Image(systemName: closed ? "chevron.right" : "chevron.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Palette.muted)
                .frame(width: 16, height: Self.headerHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(heads.isEmpty || filtering ? 0.3 : 1)
        .disabled(heads.isEmpty || filtering)
        .accessibilityLabel(name)
        .help(filtering ? say("Matching sub-sessions stay visible while a search or filter is on", "Arama ya da filtre açıkken eşleşen alt oturumlar hep görünür") : name)
    }

    private func sortTitle(_ title: String, _ key: SessionSort) -> some View {
        let active = model.sessionSort == key
        return Button {
            if active {
                model.sessionAscending.toggle()
            } else {
                model.sessionSort = key
            }
        } label: {
            HStack(spacing: 3) {
                Text(title).font(.system(size: 11.5, weight: active ? .semibold : .medium)).lineLimit(1)
                if active {
                    Image(systemName: model.sessionAscending ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
                }
            }
            .foregroundStyle(active ? Palette.ink : Palette.muted)
            .frame(height: Self.headerHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(say("Sort by \(key.title.lowercased(with: Language.current.locale)); click again to reverse", "\(key.title) sırasına göre diz; yeniden basınca yön değişir"))
    }

    @ViewBuilder
    private func name(_ account: Account, _ tint: Color) -> some View {
        let lines = Self.lines(account.title)
        if lines.count == 2 {
            VStack(spacing: -1) {
                Text(lines[0])
                Text(lines[1])
            }
            .font(.system(size: 10, weight: .medium))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(tint)
        } else {
            Text(account.title).font(.smallStrong).lineLimit(1).truncationMode(.tail).foregroundStyle(tint)
        }
    }

    private func heading(_ account: Account, _ width: CGFloat) -> some View {
        let presence = model.sessionFilter.accounts[account.id]
        let open = panel == .account(account.id)
        return Hovering { hovered in
            Button {
                panel = open ? nil : .account(account.id)
            } label: {
                HStack(spacing: 5) {
                    if account.isOpen { Circle().fill(Palette.green).frame(width: 6, height: 6) }
                    name(account, presence != nil ? Palette.accentInk : hovered || open ? Palette.ink : Palette.muted)
                }
                .padding(.horizontal, 6)
                .frame(width: width, height: Self.headerHeight)
                .backed(open ? Palette.fillDeep : hovered ? Palette.fill : Color.clear)
                .overlay(alignment: .trailing) {
                    if hovered || open {
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.muted)
                            .padding(.horizontal, 6)
                            .frame(height: Self.headerHeight)
                            .backed(open ? Palette.fillDeep : Palette.fill)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .accessibilityLabel(say("\(account.title) column options", "\(account.title) sütun seçenekleri"))
        .help(account.title + (account.isOpen ? "\n" + say("Claude is signed in to this account.", "Claude şu an bu hesapla açık.") : "")
              + "\n" + say("Click to filter by this account or add the listed sessions to it.", "Tıklayınca bu hesaba göre filtrelenir ya da listedekiler bu hesapta açılır."))
        .spot(account.id, $spots)
    }

    private func highlights(_ plan: ColumnPlan) -> some View {
        ForEach(model.accounts) { account in
            if model.sessionFilter.accounts[account.id] != nil, let index = plan.columns.firstIndex(where: { $0.id == account.id }) {
                Rectangle().fill(Palette.accent.opacity(0.08))
                    .frame(width: plan.widths[index])
                    .frame(maxHeight: .infinity)
                    .offset(x: Self.gutter + plan.widths[0..<index].reduce(0, +))
            }
        }
        .allowsHitTesting(false)
    }

    private func standing(_ row: SessionRow, _ context: Bool, _ chosen: Bool) -> some View {
        let shelf = SessionShelf.of(effective(row), accounts: known)
        let moving = shelf != SessionShelf.of(row, accounts: known)
        let text = switch shelf {
        case .archived: say("Archived in Claude. Archiving is shared by all accounts.", "Arşivlenmiş: Claude'da Arşiv listesinde. Arşiv bütün hesaplarda ortaktır.")
        case .deleted: say("Removed from every account. The conversation isn't deleted; check an account to bring it back.",
                           "Her hesaptan silinmiş: bütün hesaplarda kapalı. Konuşma silinmez; bir hesabın kutusunu işaretleyince o hesaba geri gelir.")
        default: say("Active: not archived and in at least one account.", "Aktif: arşivlenmemiş ve en az bir hesapta açık.")
        }
        return Hovering { hovered in
            let circle = !context && !chosen && (hovered || (!picked.isEmpty && shelf == .active))
            Button {
                pick(row, range: Self.keys.contains(.shift))
            } label: {
                Image(systemName: chosen ? "checkmark.circle.fill" : circle ? "circle" : shelf.icon + ".fill")
                    .font(.system(size: chosen || circle ? 13 : 11, weight: .medium))
                    .foregroundStyle(chosen ? Color.white : circle ? Palette.faint : shelf == .active ? Color.clear : shelf == .deleted ? Palette.red : Palette.yellow)
                    .overlay(alignment: .topTrailing) {
                        if moving { Circle().fill(chosen ? Color.white : Palette.accent).frame(width: 5, height: 5).offset(x: 3, y: -2) }
                    }
                    .frame(width: Self.gutter, height: Self.rowHeight)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(context)
        }
        .opacity(context ? Faded.level : 1)
        .accessibilityLabel((chosen ? say("Deselect", "Seçimi kaldır") : say("Select", "Seç")) + ": \(row.title)")
        .help((moving ? text + "\n" + say("It moves there when you press Apply.", "Uygula'ya basınca bu duruma geçecek.") : text)
              + (context ? "" : "\n\n" + say("Click to select, ⇧-click to select a range.", "Seçmek için tıklayın; ⇧ ile aradakilerin hepsi seçilir.")))
    }

    private func line(_ row: SessionRow, _ below: Int, _ context: Bool, _ striped: Bool, _ plan: ColumnPlan) -> some View {
        let chosen = picked.contains(row.id) && !context
        let aimed = if case .row(let menu)? = panel { menu.row == row.id && !menu.bulk } else { false }
        return HStack(spacing: 0) {
            standing(row, context, chosen)
            label(row, below, context, chosen).frame(width: plan.width(ColumnPlan.title), alignment: .leading)
            HStack(spacing: 0) {
                ForEach(columns) { column in
                    value(row, column, chosen)
                        .padding(.horizontal, Self.pad)
                        .frame(width: plan.width(column.rawValue), alignment: column == .origin ? .center : column == .day ? .leading : .trailing)
                }
                ForEach(model.accounts) { account in
                    cell(row, account, below > 0, chosen).frame(width: plan.width(account.id))
                }
            }
            .modifier(Faded(on: context))
            Spacer(minLength: 0)
        }
        .frame(height: Self.rowHeight)
        .backed(chosen ? Palette.accent : aimed ? Palette.chosen : striped ? Palette.card : Palette.stripe)
        .overlay(SecondaryClick { point in
            let many = picked.contains(row.id) && listed.filter { picked.contains($0.id) }.count > 1
            panel = .row(RowMenu(row: row.id, point: point, bulk: many))
        })
    }

    private func label(_ row: SessionRow, _ below: Int, _ context: Bool, _ chosen: Bool) -> some View {
        let head = below > 0 && !filtering
        let closed = model.collapsed.contains(row.id) && head
        return HStack(spacing: 3) {
            if head {
                Button {
                    if model.collapsed.remove(row.id) == nil { model.collapsed.insert(row.id) }
                } label: {
                    Image(systemName: closed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(chosen ? Color.white : Palette.muted)
                        .frame(width: 16, height: Self.rowHeight)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(closed ? say("Show sub-sessions", "Alt oturumları göster") : say("Hide sub-sessions", "Alt oturumları gizle"))
                .help(closed ? say("Show sub-sessions", "Alt oturumları göster") : say("Hide sub-sessions", "Alt oturumları gizle"))
            } else if row.fork && row.depth > 0 {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(chosen ? Color.white : Palette.muted).frame(width: 16)
            } else {
                Color.clear.frame(width: 16, height: 1)
            }
            Hovering { hovered in
                title(row, below, context, chosen, head, hovered)
                    .contentShape(.rect)
                    .onTapGesture {
                        let keys = Self.keys
                        if !context, keys.contains(.command) || keys.contains(.shift) {
                            pick(row, range: keys.contains(.shift))
                        } else {
                            model.openedSession = row.id
                        }
                    }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.openedSession = row.id }
            .help(context ? say("Doesn't match the filter; shown because one of its sub-sessions does", "Filtreye uymuyor; alt oturumlarından biri uyduğu için gösteriliyor") + "\n\n" + hint(row) : hint(row))
        }
        .padding(.leading, CGFloat(min(row.depth, 4)) * 18)
    }

    private func title(_ row: SessionRow, _ below: Int, _ context: Bool, _ chosen: Bool, _ head: Bool, _ hovered: Bool) -> some View {
        let quiet = chosen ? Color.white.opacity(0.85) : Palette.muted
        return HStack(spacing: 6) {
            Text(row.title).font(.rowStrong).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(chosen ? Color.white : hovered ? Palette.accentInk : context ? Palette.muted : Palette.ink)
                .layoutPriority(3)
            if row.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(chosen ? Color.white : row.pinnedFromParent ? Palette.faint : Palette.accentInk)
                    .rotationEffect(.degrees(45))
                    .accessibilityLabel(say("Pinned", "Pinli"))
                    .help(pinHelp(row))
            }
            if head {
                Text(say(Texts.many(below, "sub-session", "sub-sessions"), "\(below) alt oturum")).font(.note).foregroundStyle(quiet).lineLimit(1).layoutPriority(1)
            } else if row.orphan {
                Text(say("parent not listed", "üst oturumu listede yok")).font(.note).foregroundStyle(quiet).lineLimit(1).layoutPriority(1)
            }
            if !context, let place = arranger.foundByPlace(row) {
                Text(say("in \(place)", "klasörü \(place)")).font(.note).foregroundStyle(quiet).lineLimit(1).truncationMode(.middle).layoutPriority(-1)
            }
            if context {
                Text(say("shown for its sub-sessions", "alt oturumları için gösteriliyor")).font(.note).foregroundStyle(Palette.faint).lineLimit(1).layoutPriority(-1)
            }
            if let badge = badge(row) {
                ViewThatFits(in: .horizontal) {
                    tag(badge, chosen, wordy: true)
                    tag(badge, chosen, wordy: false)
                }
                .layoutPriority(2)
                .help(badge.text)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
        .padding(.trailing, hovered ? 20 : 8)
        .overlay(alignment: .trailing) {
            if hovered {
                Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .bold)).foregroundStyle(chosen ? Color.white : Palette.accentInk).padding(.trailing, 8)
            }
        }
    }

    private func tag(_ badge: Badge, _ chosen: Bool, wordy: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: badge.icon).font(.system(size: 8.5, weight: .bold))
            if wordy { Text(shortText(badge)).font(.smallStrong).lineLimit(1) }
        }
        .foregroundStyle(chosen ? Color.white : badge.tint)
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(chosen ? Color.white.opacity(0.22) : badge.soft, in: .rect(cornerRadius: 5, style: .continuous))
        .fixedSize()
        .accessibilityLabel(badge.text)
    }

    private func pinHelp(_ row: SessionRow) -> String {
        if row.pinnedFromParent { return say("Counts as pinned because its parent is pinned; it isn't pinned itself.", "Üst oturumu pinli olduğu için pinli sayılıyor; kendisi ayrıca pinlenmemiş.") }
        if !row.pinnedItself { return say("Counts as pinned because a sub-session is pinned.", "Alt oturumu pinli olduğu için pinli sayılıyor.") }
        return say("Pinned in Claude's sidebar. Pins are shared by all accounts and Macs; pin or unpin in Claude, then sync.",
                   "Pinli: Claude'da kenar çubuğunun Pinned bölümünde. Pin bütün hesaplarda ve Mac'lerde ortaktır; Claude'da pinleyince ya da pini kaldırınca eşitleme hepsine yazar.")
    }

    func mark(_ account: String?, size: CGFloat = 17) -> some View {
        let label = account.flatMap { model.accountMarks[$0] } ?? "?"
        let tint = account.flatMap { model.accountTints[$0] }.map { AccountMarks.tints[$0] }
        return Text(label)
            .font(.system(size: label.count > 1 ? 9 : 10, weight: .bold))
            .foregroundStyle(tint?.ink ?? Palette.muted)
            .padding(.horizontal, label.count > 1 ? 3 : 0)
            .frame(minWidth: size, minHeight: size)
            .background(tint?.soft ?? Palette.fillDeep, in: .capsule)
    }

    @ViewBuilder
    private func value(_ row: SessionRow, _ column: SessionColumn, _ chosen: Bool) -> some View {
        let tint = chosen ? Color.white : Palette.muted
        switch column {
        case .origin:
            if row.originAccount != nil || row.originEmail != nil {
                mark(row.originAccount.flatMap { known.contains($0) ? $0 : nil })
                    .help(say("First opened in: ", "İlk açıldığı hesap: ") + (row.originAccount.map { model.title(of: $0) } ?? row.originEmail ?? ""))
            } else {
                Text("–").foregroundStyle(tint).help(say("The account it was first opened in is unknown", "İlk açıldığı hesap bilinmiyor"))
            }
        case .size:
            Text(row.size.map(Texts.size) ?? "–").monospacedDigit().lineLimit(1).foregroundStyle(tint).help(whereabouts(row))
        case .turns:
            Text(row.turns.map(Texts.count) ?? "–").monospacedDigit().lineLimit(1).foregroundStyle(tint)
        case .day:
            Text(Texts.recent(row.lastActivity)).monospacedDigit().lineLimit(1).foregroundStyle(tint).help(Texts.moment(Date(timeIntervalSince1970: Double(row.lastActivity) / 1000)))
        }
    }

    private func cell(_ row: SessionRow, _ account: Account, _ head: Bool, _ chosen: Bool) -> some View {
        let change = pending[Cell(row: row.id, account: account.id)]
        let isOn = change ?? row.on.contains(account.id)
        let coming = !isOn && row.coming.contains(account.id)
        let incomingOnly = row.on.isEmpty && row.parked.isEmpty && !row.coming.isEmpty
        return ZStack {
            if coming {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(chosen ? Color.white : Palette.accentInk, style: StrokeStyle(lineWidth: 1.4, dash: [3, 2]))
                    .frame(width: 16, height: 16)
                    .accessibilityLabel(say("\(row.title): arriving in \(account.title)", "\(row.title): \(account.title) hesabına gelecek"))
            } else {
                Toggle(isOn: Binding(get: { isOn }, set: { set(row, account.id, $0) })) {
                    Text("\(row.title), \(account.title)")
                }
                .toggleStyle(CheckStyle(size: 16, inverted: chosen && change == nil, area: CGSize(width: 52, height: 28)))
                .disabled(locked || incomingOnly)
                .opacity(locked || incomingOnly ? 0.5 : 1)
            }
        }
        .overlay {
            if isOn && row.parent != nil && row.detached.contains(account.id) {
                Image(systemName: "scissors").font(.system(size: 8, weight: .bold)).foregroundStyle(chosen ? Color.white : Palette.muted).offset(x: 14, y: -7)
            }
        }
        .background {
            if change != nil {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isOn ? Palette.adding : Palette.removing).frame(width: 40, height: 23)
            }
        }
        .frame(height: Self.rowHeight)
        .help(cellHelp(row, account, change: change, isOn: isOn, coming: coming, head: head))
    }

    private func groupLine(_ bucket: Bucket, _ plan: ColumnPlan) -> some View {
        let closed = model.collapsedGroups.contains(bucket.id)
        return Button {
            if model.collapsedGroups.remove(bucket.id) == nil { model.collapsedGroups.insert(bucket.id) }
        } label: {
            HStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: closed ? "chevron.right" : "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Palette.muted).frame(width: 14)
                    if let account = bucket.account {
                        mark(account)
                    } else if !bucket.icon.isEmpty {
                        Image(systemName: bucket.icon).font(.system(size: 12)).foregroundStyle(Palette.muted)
                    }
                    Text(bucket.title).font(.strong).lineLimit(1).truncationMode(.middle).layoutPriority(2)
                    Text(Texts.sessions(bucket.count)).font(.note).foregroundStyle(Palette.muted).lineLimit(1).fixedSize()
                    if !bucket.detail.isEmpty && bucket.detail != bucket.title {
                        Text(bucket.detail).font(.note).foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle)
                    }
                }
                .padding(.leading, 10)
                .frame(width: Self.gutter + plan.width(ColumnPlan.title), alignment: .leading)
                ForEach(columns) { column in
                    Text(column == .size ? Texts.size(bucket.size) : "").font(.note).monospacedDigit().lineLimit(1)
                        .padding(.horizontal, Self.pad)
                        .frame(width: plan.width(column.rawValue), alignment: .trailing)
                }
                ForEach(model.accounts) { account in
                    Text(Texts.count(bucket.on[account.id] ?? 0)).font(.note).monospacedDigit().foregroundStyle(Palette.muted)
                        .frame(width: plan.width(account.id))
                }
                Spacer(minLength: 0)
            }
            .frame(height: Self.rowHeight)
            .backed(Palette.fill)
            .overlay(alignment: .bottom) { Hairline() }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(closed ? say("Expand group", "Grubu aç") : say("Collapse group. The numbers show how many of its sessions are in each account.", "Grubu kapat; sağdaki sayılar her hesapta kaç oturumun açık olduğu"))
    }

    private func selection(_ chosen: [SessionRow]) -> some View {
        let kinds = Dictionary(grouping: chosen) { SessionShelf.of(effective($0), accounts: known) }
        let parts = [SessionShelf.active, .archived, .deleted].compactMap { shelf in kinds[shelf].map { "\($0.count) \(shelf.title.lowercased(with: Language.current.locale))" } }
        return HStack(spacing: 10) {
            Text(say("\(chosen.count) selected", "\(chosen.count) oturum seçili")).font(.note.weight(.semibold)).foregroundStyle(Palette.accentInk).lineLimit(1).fixedSize()
            if parts.count > 1 { Text(parts.joined(separator: ", ")).font(.note).foregroundStyle(Palette.muted).lineLimit(1) }
            Button(say("Actions", "İşlemler")) {
                panel = .row(RowMenu(row: chosen[0].id, point: CGPoint(x: spots["actions"]?.minX ?? 60, y: (spots["actions"]?.minY ?? 0) - 4), bulk: true))
            }
            .buttonStyle(.push(height: 20))
            .spot("actions", $spots)
            .help(say("Move or delete the selected sessions; right-clicking a selected row works too", "Seçilenleri gönder ya da sil; seçili bir satıra sağ tıklayınca da açılır"))
            Button(say("Clear Selection", "Seçimi kaldır")) { picked = [] }.buttonStyle(.quiet).fixedSize()
        }
    }

    private func footer(_ shown: [SessionRow], _ plan: ColumnPlan) -> some View {
        let chosen = shown.filter { picked.contains($0.id) }
        let counted = chosen.isEmpty ? shown : chosen
        let merged = showing(.turns) && columns.first == .turns
        return HStack(spacing: 0) {
            Group {
                if chosen.isEmpty {
                    Text(say("\(Texts.sessions(shown.count)) shown", "\(shown.count) oturum gösteriliyor")).font(.note).foregroundStyle(Palette.muted).lineLimit(1)
                } else {
                    selection(chosen)
                }
            }
            .padding(.leading, 10)
            .frame(width: Self.gutter + plan.width(ColumnPlan.title) + (merged ? plan.width(SessionColumn.turns.rawValue) : 0), alignment: .leading)
            ForEach(merged ? Array(columns.dropFirst()) : columns) { column in
                Text(column == .size ? Texts.size(counted.reduce(Int64(0)) { $0 + ($1.size ?? 0) }) : "").font(.note).monospacedDigit().lineLimit(1).foregroundStyle(Palette.muted)
                    .padding(.horizontal, Self.pad)
                    .frame(width: plan.width(column.rawValue), alignment: .trailing)
            }
            ForEach(model.accounts) { account in
                Text(Texts.count(shown.filter { $0.on.contains(account.id) }.count)).font(.note).monospacedDigit().foregroundStyle(Palette.muted)
                    .frame(width: plan.width(account.id))
            }
            Spacer(minLength: 0)
        }
        .frame(height: 27)
        .help(say("Listed sessions, their total size, and how many are in each account", "Listede görünen oturumların sayısı ve toplam boyutu; sağdaki sayılar her hesapta kaçının açık olduğu"))
    }

    @ViewBuilder
    private var empty: some View {
        if !model.rowsLoaded {
            blank("hourglass", say("Loading sessions…", "Oturumlar yükleniyor…"), say("Reading the account lists on this Mac.", "Bu Mac'teki hesap listeleri okunuyor."))
        } else if model.rows.isEmpty {
            blank("tray", say("No sessions", "Oturum yok"), say("Claude's account lists on this Mac have no sessions.", "Bu Mac'te Claude'un hesap listelerinde oturum bulunamadı."))
        } else if !filtering {
            blank(model.sessionShelf.icon, say("Nothing here", "Bu sekmede oturum yok"), model.sessionShelf.help)
        } else if scope == .changing, model.preview == nil, search.isEmpty, model.sessionFilter.isEmpty {
            blank("arrow.clockwise", model.checking ? say("Checking…", "Kontrol ediliyor…") : say("Not checked yet", "Henüz kontrol edilmedi"),
                  say("Press Check to see which sessions the next sync would change.", "Eşitleyince hangi oturumların değişeceğini görmek için Kontrol et'e basın."))
        } else {
            blank("magnifyingglass", say("No matching sessions", "Eşleşen oturum yok"), say("Change the search or the filters.", "Aramayı ya da filtreyi değiştirin."))
        }
    }

    private func blank(_ symbol: String, _ title: String, _ text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 24)).foregroundStyle(Palette.faint)
            Text(title).font(.strong)
            Text(text).font(.note).foregroundStyle(Palette.muted).multilineTextAlignment(.center).frame(maxWidth: 420)
        }
        .padding(24)
    }

    private var summary: String {
        var added = 0
        var restored = 0
        var removed = 0
        for (cell, value) in pending where model.accounts.contains(where: { $0.id == cell.account }) {
            if !value {
                removed += 1
            } else if model.rows.first(where: { $0.id == cell.row })?.parked.contains(cell.account) == true {
                restored += 1
            } else {
                added += 1
            }
        }
        var pieces: [String] = []
        let archiving = model.pendingArchive.values.filter { $0 }.count
        let unarchiving = model.pendingArchive.count - archiving
        if archiving > 0 { pieces.append(say("\(archiving) to archive", "\(archiving) arşivlenecek")) }
        if unarchiving > 0 { pieces.append(say("\(unarchiving) to unarchive", "\(unarchiving) arşivden çıkarılacak")) }
        if added > 0 { pieces.append(say("\(added) to add", "\(added) eklenecek")) }
        if restored > 0 { pieces.append(say("\(restored) to restore", "\(restored) geri getirilecek")) }
        if removed > 0 { pieces.append(say("\(removed) to remove", "\(removed) çıkarılacak")) }
        return pieces.joined(separator: " · ")
    }

    private var quits: Bool {
        pending.contains { !$0.value && model.holds($0.key.account) } || model.pendingArchive.keys.contains { id in
            model.rows.first(where: { $0.id == id })?.on.contains(where: model.holds) ?? false
        }
    }

    private var caption: String {
        if quits {
            return say("This touches the account Claude is signed in to. Claude quits, the changes are applied, and it reopens.",
                       "Claude'un açık hesabına dokunan değişiklik var; Claude kapatılır, uygulanır ve yeniden açılır.")
        }
        if pending.contains(where: { $0.value && model.holds($0.key.account) }) {
            return say("Sessions added to the current account show up after Claude restarts.", "Açık hesaba eklenenler Claude yeniden başlayınca görünür.")
        }
        return model.settings.remote.isEmpty ? say("Applies to this Mac only until a repo is connected.", "Repo kurulana kadar yalnız bu Mac'te geçerli.")
            : say("Syncs right after, so your other Macs match.", "Ardından eşitlenir; öteki Mac'lerde de aynı olur.")
    }

    @ViewBuilder
    private var bar: some View {
        if let text = model.notice {
            strip {
                Label {
                    Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.amber)
                }
                Spacer(minLength: 8)
                Button(say("OK", "Tamam")) { model.notice = nil }.buttonStyle(.push(height: 28))
            }
        }
        if locked {
            EmptyView()
        } else if waits {
            strip {
                VStack(alignment: .leading, spacing: 2) {
                    if let problem = model.assignProblem { problemText(problem) }
                    Text(summary).font(.strong).monospacedDigit().lineLimit(1)
                    Text(caption).font(.note).foregroundStyle(Palette.muted).lineLimit(2)
                }
                Spacer(minLength: 8)
                Button(say("Cancel", "Vazgeç"), action: undoAll).buttonStyle(.push(height: 28)).help(say("Discard these changes (Esc)", "Değişikliklerden vazgeç (Esc)"))
                Button(quits ? say("Quit Claude & Apply", "Claude'u kapatıp uygula") : say("Apply", "Uygula")) { model.applyPending() }
                    .buttonStyle(.push(.primary, height: 28))
                    .keyboardShortcut(.return, modifiers: .command)
                    .help(quits ? say("⌘↩ · Quits Claude, applies the changes and reopens it", "⌘↩ · Claude'u kapatır, değişiklikleri uygular, Claude'u yeniden açar")
                        : model.settings.remote.isEmpty ? say("⌘↩ · Applies the changes (no sync, because no repo is connected)", "⌘↩ · Değişiklikleri uygular (repo kurulmadığı için eşitlenmez)")
                        : say("⌘↩ · Applies the changes and syncs", "⌘↩ · Değişiklikleri uygular ve eşitler"))
            }
        } else if let problem = model.assignProblem {
            strip {
                problemText(problem)
                Spacer(minLength: 8)
                Button(say("OK", "Tamam")) { model.assignProblem = nil }.buttonStyle(.push(height: 28))
            }
        } else if model.needsRestart {
            strip {
                Label(StatusText.restart(model, brief: true), systemImage: "info.circle").lineLimit(3)
                Spacer(minLength: 8)
                Button(say("Restart Claude", "Claude'u yeniden başlat")) { model.restartClaude() }.buttonStyle(.push(height: 28))
            }
        }
    }

    private func problemText(_ problem: String) -> some View {
        ScrollView {
            Label(problem, systemImage: "exclamationmark.triangle.fill")
                .font(.note)
                .foregroundStyle(Palette.red)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 96)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func strip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 10, content: content)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(minHeight: 52)
            .backed(Palette.bar)
            .overlay(alignment: .top) { Hairline(tint: Palette.edge) }
    }
}

struct Faded: ViewModifier {
    static let level = 0.32

    let on: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .opacity(on && !hovering ? Faded.level : 1)
            .onHover { hovering = $0 }
    }
}

extension View {
    func spot(_ name: String, _ spots: Binding<[String: CGRect]>) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { spots.wrappedValue[name] = $0 }
    }
}
