import AppKit
import SwiftUI

extension AppModel {
    static func sample(_ state: String) -> AppModel {
        let model = AppModel(loads: false)
        model.isSample = true
        model.versionSince = Calendar.current.date(byAdding: .hour, value: -3, to: Date())
        model.collapsed = state == "daraltilmis" ? ["r1"] : []
        let personal = "aaaaaaaa-0000-4000-8000-000000000001"
        let work = "aaaaaaaa-0000-4000-8000-000000000002"
        let second = "aaaaaaaa-0000-4000-8000-000000000003"
        let home = "/Users/jordan"
        let names = [
            "r1": say("Checkout flow redesign", "Ödeme akışını yeniden tasarla"),
            "r8": say("Compare competitor pricing pages", "Rakiplerin fiyat sayfalarını karşılaştır"),
            "r9": say("Collect checkout screenshots", "Ödeme ekranlarının görüntülerini topla"),
            "r2": say("Clean up stale branches", "Eski dalları temizle"),
            "r3": say("Database backup plan", "Veritabanı yedekleme planı"),
            "r4": say("Set up the test iPad", "Test iPad'ini kur"),
            "r5": say("Export invoices to CSV", "Faturaları CSV'ye aktar"),
            "r6": say("Move the API to the new server", "API'yi yeni sunucuya taşı"),
            "r7": say("Old prototype", "Eski prototip"),
            "r10": say("Weekly report script", "Haftalık rapor betiği"),
            "r11": say("Fix the flaky login test", "Kararsız giriş testini düzelt"),
            "r12": say("Release notes for 2.4", "2.4 sürüm notları"),
            "r13": say("Speed up the CI pipeline", "CI hattını hızlandır"),
            "r14": say("Onboarding accessibility audit", "Karşılama ekranı erişilebilirlik denetimi"),
            "r15": say("Landing page copy", "Tanıtım sayfası metni"),
            "r16": say("Push notification service", "Anlık bildirim servisi"),
        ]
        let name = { (id: String) in names[id] ?? id }
        model.settings = Settings(remote: "jordan/claude-sessions")
        model.repository = .ready
        model.accounts = [
            Account(id: personal, email: "jordan@example.com", sessions: 54, isOpen: true, canSwitch: true, stale: false),
            Account(id: work, email: "jordan.lee@acme.example", sessions: 90, isOpen: false, canSwitch: true, stale: false),
            Account(id: second, email: "hello@studio.example", sessions: 12, isOpen: false, canSwitch: false, stale: false),
        ]
        var report = SyncReport()
        report.started = Date().addingTimeInterval(-18)
        report.finished = Date()
        report.lastPusher = "Mac-mini"
        report.lastPushedAt = Date().addingTimeInterval(-3_600)
        report.uploadedBytes = 27_000_000
        report.downloadedBytes = 3_400_000
        report.accounts = [
            personal: AccountActivity(sent: 3, received: 0, sentBytes: 27_000_000, receivedBytes: 0),
            work: AccountActivity(sent: 0, received: 2, sentBytes: 0, receivedBytes: 3_400_000, added: 1),
        ]
        report.sessions = [
            SessionChange(id: "s1", title: name("r1"), folder: home + "/Projects/storefront", sent: 21_000_000, received: 0, state: "ok", host: GitStore.hostName),
            SessionChange(id: "s2", title: name("r4"), folder: home, sent: 6_000_000, received: 0, state: "ok", host: GitStore.hostName),
            SessionChange(id: "s3", title: name("r2"), folder: home + "/Projects/storefront", sent: 0, received: 2_300_000, state: "ok", host: "Mac-mini"),
            SessionChange(id: "s4", title: name("r3"), folder: home + "/Projects/infra", sent: 0, received: 1_100_000, state: "forked", host: "Mac-mini"),
        ]
        let rows: [(String, String, String, Int, String, [String], [String], String?, Int)] = [
            ("r1", name("r1"), home + "/Projects/storefront", 0, "Mac-mini", [personal], [], nil, 0),
            ("r8", name("r8"), home + "/Projects/storefront", 0, "Mac-mini", [personal], [], "r1", 1),
            ("r9", name("r9"), home + "/Projects/storefront", 1, "Mac-mini", [personal], [], "r8", 2),
            ("r2", name("r2"), home + "/Projects/storefront", 1, GitStore.hostName, [personal, work], [], nil, 0),
            ("r3", name("r3"), home + "/Projects/infra", 2, "Mac-mini", [personal, work], [], nil, 0),
            ("r4", name("r4"), home, 3, GitStore.hostName, [personal], [second], nil, 0),
            ("r5", name("r5"), home + "/Documents/invoices", 6, "Mac-mini", [work], [], nil, 0),
            ("r6", name("r6"), home + "/Projects/api", 9, GitStore.hostName, [work, second], [], nil, 0),
            ("r7", name("r7"), home + "/Projects/sandbox", 30, "Mac-mini", [], [personal, work], nil, 0),
            ("r11", name("r11"), home + "/Projects/storefront", 0, GitStore.hostName, [personal, work], [], nil, 0),
            ("r12", name("r12"), home + "/Projects/storefront", 2, "Mac-mini", [work], [], nil, 0),
            ("r13", name("r13"), home + "/Projects/infra", 4, "MacBook-Pro", [work, second], [], nil, 0),
            ("r14", name("r14"), home + "/Projects/storefront", 5, GitStore.hostName, [personal], [], nil, 0),
            ("r15", name("r15"), home + "/Projects/website", 7, "Mac-mini", [second], [], nil, 0),
            ("r16", name("r16"), home + "/Projects/api", 12, "MacBook-Pro", [work], [], nil, 0),
        ]
        model.rows = rows.map { id, title, folder, days, host, on, parked, parent, depth in
            SessionRow(id: id, title: title, folder: folder, lastActivity: Int64((Date().timeIntervalSince1970 - Double(days) * 86_400) * 1000),
                       host: host, on: Set(on), parked: Set(parked), transcripts: [id], parent: parent, depth: depth, fork: id == "r9",
                       originAccount: on.first ?? parked.first, originHost: id == "r3" || id == "r6" ? GitStore.hostName : host)
        }
        let facts: [String: (Int64?, Int?, Bool)] = [
            "r1": (412_000_000, 640, false), "r8": (96_000_000, 120, false), "r9": (8_400_000, 22, false),
            "r2": (31_000_000, 88, false), "r3": (188_000_000, 310, false), "r4": (2_100_000, 14, true),
            "r5": (54_000_000, 96, false), "r6": (1_200_000_000, 2_310, false), "r7": (nil, 40, true),
            "r11": (64_000_000, 212, false), "r12": (3_200_000, 18, false), "r13": (142_000_000, 377, false),
            "r14": (12_000_000, 41, false), "r15": (1_400_000, 9, false), "r16": (420_000_000, 905, false),
        ]
        model.rows = model.rows.map { row in
            var row = row
            if let fact = facts[row.id] {
                (row.size, row.turns, row.archived) = fact
            }
            row.created = row.lastActivity - 86_400_000 * 20
            row.folderMissing = row.id == "r5"
            row.pinned = row.id == "r1" || row.id == "r3"
            return row
        }
        if state == "onizleme" {
            model.pendingArchive = ["r2": true]
        }
        if state == "acik" {
            model.sessionFilter.accounts = [work: .on]
        }
        if state == "gruplu" {
            model.sessionGrouping = .folder
            model.sessionSort = .size
            model.sessionFilter.originAccounts = [personal]
            model.sessionFilter.periods = [.month]
        }
        model.heldAccount = personal
        model.rowsLoaded = true
        model.samplePending = [
            Assignment(row: "r1", account: second, on: true),
            Assignment(row: "r4", account: work, on: true),
            Assignment(row: "r3", account: personal, on: false),
        ]
        for change in model.samplePending {
            for member in Assigner.family(of: change.row, in: model.rows, account: change.account) {
                model.pending[SessionCell(row: member.id, account: change.account)] = change.on
            }
        }
        model.login = "jordan"
        model.found = [
            FoundRepository(name: "jordan/claude-sessions", created: Date().addingTimeInterval(-86_400 * 3), pushed: Date().addingTimeInterval(-3_600),
                            host: "Mac-mini", hasData: true, kilobytes: 4_400_000, canWrite: true),
            FoundRepository(name: "jordan/claude-sesions", created: Date().addingTimeInterval(-7_200), pushed: Date().addingTimeInterval(-7_190),
                            host: "MacBook-Pro", hasData: false, kilobytes: 2, canWrite: true),
            FoundRepository(name: "acme/team-sessions", created: Date().addingTimeInterval(-86_400 * 20), pushed: Date().addingTimeInterval(-86_400 * 2),
                            host: "Mac-Studio", hasData: true, kilobytes: 1_250_000, canWrite: true),
        ]
        switch state {
        case "yeni", "gecis":
            model.report = report
            model.pendingChange = RepositoryChange(
                name: state == "yeni" ? "jordan/claude-sesion" : "jordan/claude-sesions", current: "jordan/claude-sessions", exists: state == "gecis")
        case "setup":
            model.settings = Settings()
            model.repository = nil
            model.login = "jordan"
        case "idle":
            report.uploadedBytes = 0
            report.downloadedBytes = 0
            report.accounts = [:]
            report.sessions = []
            model.report = report
        case "sync":
            var progress = SyncProgress()
            progress.phase = .pushing
            progress.speed = say("5.3 MB/s", "5,3 MB/sn")
            progress.downloadTotal = 3_400_000
            progress.downloadDone = 3_400_000
            progress.uploadTotal = 27_000_000
            progress.uploadDone = 12_150_000
            progress.downloadSessions = 2
            progress.uploadSessions = 3
            progress.accounts = [
                personal: AccountProgress(uploadTotal: 27_000_000, uploadDone: 12_150_000, uploadSessions: 3),
                work: AccountProgress(downloadTotal: 3_400_000, downloadDone: 3_400_000, downloadSessions: 2),
            ]
            model.progress = progress
        case "onizleme":
            model.report = report
            var preview = SyncPreview()
            preview.flows["r1"] = SessionFlow(down: 4_200_000)
            preview.flows["r3"] = SessionFlow(up: 310_000, folder: true)
            preview.flows["r2"] = SessionFlow(folder: true)
            preview.folders = [home + "/Projects/reports", home + "/Projects/infra"]
            preview.flows["r5"] = SessionFlow(fork: true)
            preview.flows["r6"] = SessionFlow(up: 1_100_000, onlyHere: true)
            preview.flows["r10"] = SessionFlow(down: 3_100_000, onlyThere: true)
            preview.flows["r7"] = SessionFlow(dormant: true)
            preview.flows["r4"] = SessionFlow(up: 52_000, busy: true)
            for (id, here, there) in [("r1", 30, 42), ("r3", 15, 12), ("r6", 18, 0), ("r10", 0, 42)] {
                preview.owners[id] = "u-" + id
                preview.turns["u-" + id] = SessionTurns(here: here > 0 ? here : nil, there: there > 0 ? there : nil)
            }
            model.preview = preview
            model.rows.insert(SessionRow(id: "r10", title: name("r10"), folder: home + "/Projects/reports",
                                         lastActivity: Int64(Date().timeIntervalSince1970 * 1000), host: "MacBook-Pro", on: [], parked: [],
                                         transcripts: ["r10"], coming: [personal, work]), at: 0)
            model.samplePending = []
            model.pending = [:]
        case "sorunlu":
            report.forks = [ForkNote(session: "s4", fork: "f4", name: name("r3") + " (Mac-mini çatalı)", keptLocal: true),
                            ForkNote(session: "s5", fork: "f5", name: name("r5") + " (MacBook-Pro çatalı)", keptLocal: false)]
            report.problems = (0..<36).map { number in
                let session = ["03dc37b2-fae7-4327-8e1a-bee04e849ba7", "1a29c609-33a3-47d4-8a95-82e75ff75146", "5c1e0b9a-1111-4222-8333-444455556666"][number % 3]
                return "projects/_home-Projects-storefront/\(session)/subagents/agent-\(number).jsonl: "
                    + say("the destination has a file with the same name but different content (local 48120 bytes, incoming 51377 bytes); it will be compared in the next sync",
                          "hedefte aynı adlı ama farklı içerikli bir dosya var (buradaki 48120 bayt, gelen 51377 bayt); bir sonraki eşitlemede karşılaştırılacak")
            }
            report.recordsWaiting = 25
            report.needsRestart = true
            model.report = report
        case "hesaplaniyor":
            model.report = report
            model.previewing = true
            model.samplePending = []
            model.pending = [:]
        case "guncel":
            model.report = report
            model.preview = SyncPreview()
            model.samplePending = []
            model.pending = [:]
        case "secili":
            model.report = report
            model.preview = SyncPreview()
            model.sessionFilter.accounts = [work: .off]
            model.samplePending = []
            model.pending = [:]
        case "durduruldu":
            model.report = report
            model.halted = true
        case "uzak":
            model.report = report
            model.remoteLook = .ahead("MacBook-Pro", Date().addingTimeInterval(-1_500))
        case "ayni":
            model.report = report
            model.remoteLook = .same(Date())
        case "bakamadi":
            model.report = report
            model.remoteLook = .failed("git ls-remote: fatal: unable to access 'https://github.com/jordan/claude-sessions.git/': Could not resolve host: github.com")
        case "fork":
            report.forks = [ForkNote(session: "s4", fork: "f4", name: name("r3") + " (Mac-mini çatalı)", keptLocal: true)]
            report.recordsAdded = 2
            report.recordsAppeared = 2
            report.needsRestart = true
            model.report = report
            model.arrived = 2
            model.arrivedAt = Date()
        default:
            model.report = report
        }
        return model
    }
}

enum Snapshot {
    static func write(_ name: String, to url: URL) throws {
        _ = NSApplication.shared
        let pieces = name.split(separator: "-", maxSplits: 1).map(String.init)
        let model = AppModel.sample(pieces.count > 1 ? pieces[1] : "done")
        let content: AnyView
        var size: NSSize?
        switch pieces.first {
        case "menu":
            content = AnyView(MenuView(model: model))
        case "window":
            let wanted = pieces.count > 1 ? pieces[1] : Page.sessions.rawValue
            let page = Page(rawValue: wanted)
            let sample = AppModel.sample(page == nil ? wanted : "done")
            if wanted == "sessions-clean" {
                sample.samplePending = []
                sample.pending = [:]
            }
            content = AnyView(MainWindow(model: sample, start: page ?? .sessions))
            size = SyncApp.windowSize
        case "page":
            content = AnyView(SessionsPage(model: model, page: .constant(.sessions)).frame(width: 760, height: 600).font(.row).foregroundStyle(Palette.ink).background(Palette.page))
        default:
            throw Failure(say("Unknown view: \(name)", "bilinmeyen görünüm: \(name)"))
        }
        let host = NSHostingView(rootView: content)
        let frame = NSRect(origin: .zero, size: size ?? host.fittingSize)
        NSApp.setActivationPolicy(.accessory)
        let style: NSWindow.StyleMask = size == nil ? [.borderless] : [.titled, .closable, .resizable]
        let window = NSWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        window.title = "Claude Git Sync"
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(1.2))
        let bounds = host.bounds
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width) * 2, pixelsHigh: Int(bounds.height) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw Failure(say("The picture couldn't be taken", "görüntü alınamadı"))
        }
        image.size = bounds.size
        host.cacheDisplay(in: bounds, to: image)
        guard let data = image.representation(using: .png, properties: [:]) else {
            throw Failure(say("The picture couldn't be written", "görüntü yazılamadı"))
        }
        try data.write(to: url)
    }
}
