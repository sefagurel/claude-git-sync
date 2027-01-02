import AppKit
import Foundation
import ServiceManagement

enum RemoteLook: Equatable {
    case checking
    case same(Date)
    case ahead(String?, Date?)
    case failed(String)

    static func check(paths: AppPaths, settings: Settings) -> RemoteLook {
        do {
            let tip = try GitStore(paths: paths, remote: settings.remoteURL, host: GitStore.hostName).peekTip()
            guard let tip, tip != LocalIndex.commit(paths.indexFile, remote: settings.remoteURL) else { return .same(Date()) }
            let pushed = settings.githubName.flatMap { GitHub.commit($0, tip) }
            return .ahead(pushed?.name, pushed?.date)
        } catch {
            return .failed(settings.address.map { Elsewhere.explain(error.localizedDescription, $0) } ?? error.localizedDescription)
        }
    }
}

struct RepositoryChange: Equatable, Identifiable {
    var name: String
    var current: String
    var exists: Bool
    var ours = true

    var id: String { "\(current)>\(name)" }
}

final class AppModel: ObservableObject {
    private(set) var paths = AppPaths.standard()
    @Published var settings: Settings {
        didSet {
            paths.remote = settings.remote
            Place.follow(settings)
        }
    }
    @Published var hiddenAccounts: [Account] = []
    @Published var accounts: [Account] = [] {
        didSet {
            let items = accounts.map { (id: $0.id, address: $0.title) }
            accountMarks = AccountMarks.labels(items)
            accountTints = AccountMarks.tintOrder(items)
        }
    }
    @Published var accountMarks: [String: String] = [:]
    @Published var accountTints: [String: Int] = [:]
    @Published var progress: SyncProgress?
    @Published var report: SyncReport?
    @Published var failure: String?
    @Published var busy: String?
    @Published var repository: RepositoryState?
    @Published var login: String?
    @Published var setupProblem: String?
    @Published var found: [FoundRepository] = []
    @Published var pendingChange: RepositoryChange?
    @Published var searching = false
    @Published var searchProblem: String?
    @Published var rows: [SessionRow] = []
    @Published var keptMarks: Set<String> = []
    @Published var heldAccount: String?
    @Published var arrivedAt = UserDefaults.standard.object(forKey: "arrivedAt") as? Date {
        didSet {
            guard !isSample else { return }
            UserDefaults.standard.set(arrivedAt, forKey: "arrivedAt")
        }
    }
    @Published var arrived = UserDefaults.standard.integer(forKey: "arrived") {
        didSet {
            guard !isSample else { return }
            UserDefaults.standard.set(arrived, forKey: "arrived")
        }
    }
    @Published var assignProblem: String?
    @Published var notice: String?
    @Published var pending: [SessionCell: Bool] = [:]
    @Published var pendingArchive: [String: Bool] = [:]
    @Published var sessionSearch = ""
    @Published var openedSession: String?
    @Published var sessionScope = SessionScope.all
    @Published var sessionGrouping = SessionGrouping.none
    @Published var sessionSort = SessionSort(rawValue: UserDefaults.standard.string(forKey: "sessionSort") ?? "") ?? .activity {
        didSet {
            if oldValue != sessionSort { sessionAscending = sessionSort.startsAscending }
            guard !isSample else { return }
            UserDefaults.standard.set(sessionSort.rawValue, forKey: "sessionSort")
        }
    }
    @Published var sessionAscending = UserDefaults.standard.bool(forKey: "sessionAscending") {
        didSet {
            guard !isSample else { return }
            UserDefaults.standard.set(sessionAscending, forKey: "sessionAscending")
        }
    }
    @Published var hiddenColumns = Set(UserDefaults.standard.stringArray(forKey: "sessionColumnsHidden") ?? [SessionColumn.origin.rawValue]) {
        didSet {
            guard !isSample else { return }
            UserDefaults.standard.set(hiddenColumns.sorted(), forKey: "sessionColumnsHidden")
        }
    }
    @Published var columnWidths = (UserDefaults.standard.dictionary(forKey: "sessionColumnWidths") as? [String: Double]) ?? [:] {
        didSet {
            guard !isSample else { return }
            UserDefaults.standard.set(columnWidths, forKey: "sessionColumnWidths")
        }
    }
    @Published var language = Language.current {
        didSet {
            Language.current = language
            guard !isSample else { return }
            UserDefaults.standard.set(language.rawValue, forKey: Language.key)
            Language.settleMenus()
        }
    }
    @Published var theme = Theme.stored {
        didSet {
            theme.apply()
            guard !isSample else { return }
            UserDefaults.standard.set(theme.rawValue, forKey: Theme.key)
        }
    }
    @Published var syncsByItself = UserDefaults.standard.bool(forKey: "syncsByItself") {
        didSet {
            guard !isSample else { return }
            UserDefaults.standard.set(syncsByItself, forKey: "syncsByItself")
            followSessions()
        }
    }
    @Published var updatesByItself = UserDefaults.standard.object(forKey: "updatesByItself") as? Bool ?? true {
        didSet {
            guard !isSample else { return }
            UserDefaults.standard.set(updatesByItself, forKey: "updatesByItself")
            if !updatesByItself { updateStopper?.stop() } else if Updater.blocker == nil { lookForUpdate() }
        }
    }
    @Published var opensAtLogin = SMAppService.mainApp.status == .enabled
    @Published var sessionFilter = SessionFilter()
    @Published var sessionShelf = SessionShelf.all
    @Published var collapsedGroups: Set<String> = []
    @Published var rowsLoaded = false
    @Published var remoteLook: RemoteLook?
    @Published var collapsed = Set(UserDefaults.standard.stringArray(forKey: "collapsedSessions") ?? []) {
        didSet {
            guard !isSample else { return }
            UserDefaults.standard.set(collapsed.sorted(), forKey: "collapsedSessions")
        }
    }
    @Published var preview: SyncPreview?
    @Published var previewing = false
    private var reloadedAt: Date?
    private var previewer: SyncEngine?
    private var updateTimer: Timer?
    private var sessionTimer: Timer?
    private var sessionWatch: DispatchSourceFileSystemObject?
    private var sessionFiles: Set<String> = []
    private var openSessions: Set<String> = []
    private var syncDue = false
    private var stagedUpdate: Updater.Staged?
    private var lookingForUpdate = false
    private var updateStopper: Stopper?
    @Published var halted = false
    @Published var stopping = false
    private var running: SyncEngine?
    @Published var claudeOpen = ClaudeApp.isRunning
    @Published var requestedPage: Page?
    @Published var statusRequested = false
    @Published var versionSince: Date?
    @Published var readyUpdate: String?
    var isSample = false
    var samplePending: [Assignment] = []

    static var suggestedName: String { say("claude-sessions", "claude-konusmalar") }
    static var notClosed: String {
        say("Claude didn't quit. Something may still be running; quit Claude yourself and try again.", "Claude kapanmadı. Süren bir iş olabilir; Claude'u kendiniz kapatıp yeniden deneyin.")
    }

    var suggestedRemote: String {
        login.map { "\($0)/\(AppModel.suggestedName)" } ?? AppModel.suggestedName
    }

    init(loads: Bool = true) {
        settings = loads ? Settings.load(paths.settingsFile) : Settings()
        guard loads else { return }
        paths.remote = settings.remote
        Place.follow(settings)
        Log.use(paths.state)
        Log.write(say("app launched · version \(Log.version) · Mac \(GitStore.hostName) · repo \(settings.remote.isEmpty ? "not chosen" : settings.shown)", "uygulama açıldı · sürüm \(Log.version) · Mac \(GitStore.hostName) · repo \(settings.remote.isEmpty ? "seçilmedi" : settings.remote)"))
        report = storedReport()
        refreshAccounts()
        loadRows()
        checkRepository()
        findRepositories()
        refreshLogin()
        settleArrival()
        fitColumns()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == ClaudeApp.bundleID else { return }
                self.claudeChanged()
            }
        }
        startUpdates()
        followSessions()
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            // The network needs a moment to come back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
                guard let self, self.syncsByItself else { return }
                self.syncDue = true
                self.syncIfDue()
            }
        }
    }

    private func followSessions() {
        sessionTimer?.invalidate()
        sessionTimer = nil
        sessionWatch?.cancel()
        sessionWatch = nil
        syncDue = false
        guard syncsByItself else { return }
        openSessions = LiveSessions.read(paths.liveSessions)
        let timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.syncIfDue() }
        timer.tolerance = 15
        sessionTimer = timer
        watchSessions()
    }

    /// Claude removes a session's file when it closes; watching the folder also catches one that opens and closes between two looks.
    private func watchSessions() {
        guard sessionWatch == nil else { return }
        let descriptor = open(paths.liveSessions.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .delete, .rename], queue: .main)
        watch.setCancelHandler { close(descriptor) }
        watch.setEventHandler { [weak self] in
            guard let self, let watch = self.sessionWatch else { return }
            if !watch.data.isDisjoint(with: [.delete, .rename]) {
                watch.cancel()
                self.sessionWatch = nil
            }
            let files = self.sessionFileNames
            let closed = !self.sessionFiles.isSubset(of: files)
            self.sessionFiles = files
            guard closed else { return }
            self.syncDue = true
            // Claude may still be writing the end of the conversation.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.syncIfDue() }
        }
        sessionFiles = sessionFileNames
        sessionWatch = watch
        watch.resume()
    }

    private var sessionFileNames: Set<String> {
        Set(FileOps.names(in: paths.liveSessions).filter { $0.hasSuffix(".json") })
    }

    /// Syncs once a session has closed. While something else is going on it stays due and is tried again at the next look.
    private func syncIfDue() {
        guard syncsByItself else { return }
        watchSessions()
        let open = LiveSessions.read(paths.liveSessions)
        if !openSessions.isSubset(of: open) { syncDue = true }
        openSessions = open
        guard syncDue, StatusText.canSync(self), pending.isEmpty, pendingArchive.isEmpty, pendingChange == nil else { return }
        syncDue = false
        Log.write(say("syncing by itself: a session closed or the Mac woke up", "kendiliğinden eşitleme: bir oturum kapandı ya da Mac uyandı"))
        sync()
    }

    /// The system keeps this setting, and it can also be changed in System Settings.
    func lookAtLoginItem() {
        guard !isSample else { return }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    func setOpensAtLogin(_ on: Bool) {
        guard !isSample else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            Log.write(say("open at login: \(Log.describe(error))", "girişte açılma: \(Log.describe(error))"))
            // A login item the user turned off in System Settings can only be turned on there; that isn't a failure to report.
            if SMAppService.mainApp.status != .requiresApproval {
                notice = say("Open at login couldn't be changed: \(error.localizedDescription)", "Girişte açılma değiştirilemedi: \(error.localizedDescription)")
            }
        }
        if on, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        lookAtLoginItem()
    }

    private func startUpdates() {
        let defaults = UserDefaults.standard
        let from = defaults.string(forKey: "updatedFrom")
        if let from {
            defaults.removeObject(forKey: "updatedFrom")
            Log.write(say("update: now running \(Log.number) (was \(from))", "güncelleme: artık \(Log.number) çalışıyor (önceki \(from))"))
        }
        let running = "\(Log.number) \(Log.built ?? "")"
        if defaults.string(forKey: "versionSeen") != running {
            defaults.set(running, forKey: "versionSeen")
            defaults.set(Date(), forKey: "versionSince")
        }
        versionSince = defaults.object(forKey: "versionSince") as? Date
        if let blocker = Updater.blocker {
            Log.write(say("update: automatic updates are off: \(blocker)", "güncelleme: kendiliğinden güncelleme kapalı: \(blocker)"))
            return
        }
        updateTimer = Timer.scheduledTimer(withTimeInterval: Updater.interval, repeats: true) { [weak self] _ in
            self?.lookForUpdate()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.lookForUpdate() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { self?.lookForUpdate() }
        }
    }

    func lookForUpdate() {
        guard updatesByItself else { return }
        if let stagedUpdate {
            installUpdate(stagedUpdate)
            return
        }
        guard !lookingForUpdate else { return }
        lookingForUpdate = true
        let stopper = Stopper()
        updateStopper = stopper
        let paths = paths
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try Updater.prepare(paths: paths, stopper: stopper) }
            DispatchQueue.main.async {
                self.lookingForUpdate = false
                self.updateStopper = nil
                if stopper.isStopped {
                    // Switched off meanwhile, and maybe on again.
                    self.lookForUpdate()
                    return
                }
                switch result {
                case .success(let staged?):
                    self.stagedUpdate = staged
                    self.readyUpdate = staged.version
                    self.installUpdate(staged)
                case .success(nil):
                    break
                case .failure(let error):
                    Log.write(say("update: \(Log.describe(error))", "güncelleme: \(Log.describe(error))"))
                }
            }
        }
    }

    var versionLine: String {
        let number = Log.number
        guard let versionSince else { return say("Version \(number)", "Sürüm \(number)") }
        return say("Version \(number) · updated \(Texts.moment(versionSince))", "Sürüm \(number) · güncellendi: \(Texts.moment(versionSince))")
    }

    var readyUpdateLine: String? {
        guard updatesByItself else { return nil }
        return readyUpdate.map { say("Version \($0) is ready and installs when the app is idle", "\($0) sürümü hazır; uygulama boşta kalınca kurulacak") }
    }

    private var mainWindowVisible: Bool {
        NSApp.windows.contains { $0.isVisible && ($0.identifier?.rawValue ?? "").hasPrefix(SyncApp.windowID) }
    }

    private var readyToRestart: Bool {
        progress == nil && busy == nil && !stopping && pending.isEmpty && pendingArchive.isEmpty && pendingChange == nil
            && !(mainWindowVisible && NSApp.isActive)
    }

    private func installUpdate(_ staged: Updater.Staged) {
        guard updatesByItself, readyToRestart, let lock = try? FileLock(paths.lockFile) else { return }
        do {
            try Updater.install(staged, paths: paths)
        } catch {
            lock.release()
            stagedUpdate = nil
            readyUpdate = nil
            Log.write(say("update: couldn't install \(staged.version): \(Log.describe(error))", "güncelleme: \(staged.version) kurulamadı: \(Log.describe(error))"))
            return
        }
        lock.release()
        updateTimer?.invalidate()
        UserDefaults.standard.set(Log.number, forKey: "updatedFrom")
        Updater.relaunch(showingWindow: mainWindowVisible)
    }

    private func claudeChanged() {
        claudeOpen = ClaudeApp.isRunning
        heldAccount = AccountDirectory.openAccount(paths)
        settleArrival()
    }

    private func arrive(_ count: Int) {
        guard count > 0 else { return }
        arrived = (appearsAfterRestart ? arrived : 0) + count
        arrivedAt = Date()
    }

    private func settleArrival() {
        guard !isSample, arrivedAt != nil, !appearsAfterRestart else { return }
        arrivedAt = nil
        arrived = 0
    }

    private func fitColumns() {
        guard UserDefaults.standard.integer(forKey: "sessionColumnsEra") < 2 else { return }
        columnWidths = [:]
        UserDefaults.standard.set(2, forKey: "sessionColumnsEra")
    }

    private func refreshLogin() {
        DispatchQueue.global(qos: .utility).async {
            let name = GitHub.login()
            DispatchQueue.main.async { self.login = name }
        }
    }

    private func storedReport() -> SyncReport? {
        SyncReport.load(paths.reportFile) ?? paths.earlier("last-report").flatMap(SyncReport.load)
    }

    func findRepositories() {
        guard !isSample, !searching else { return }
        searching = true
        searchProblem = nil
        DispatchQueue.global(qos: .utility).async {
            let result = Result {
                try GitHub.find { partial in
                    DispatchQueue.main.async { self.found = partial }
                }
            }
            DispatchQueue.main.async {
                self.searching = false
                switch result {
                case .success(let found):
                    self.found = found
                    if found.contains(where: { $0.hasData == nil }) {
                        self.searchProblem = say("GitHub didn't return details for some repos. Use the refresh button to try again.", "Bazı depoların ayrıntısı GitHub'dan alınamadı; yenile düğmesiyle yeniden deneyin.")
                    }
                case .failure(let error): self.searchProblem = error.localizedDescription
                }
            }
        }
    }

    var repositoryNeedsChange: Bool {
        switch repository {
        case .missing, .open, .readOnly, .foreign, .wrongBranch: return true
        default: return false
        }
    }

    private static var syncingNow: String {
        say("The repo can't be changed during a sync. Try again when it finishes.", "Eşitleme sürerken repo değiştirilemez; eşitleme bitince yeniden deneyin.")
    }

    func connect(_ text: String) {
        guard !isSample else { return }
        guard busy == nil, progress == nil else {
            setupProblem = AppModel.syncingNow
            return
        }
        if let address = GitAddress(text), !address.isGitHub {
            connectElsewhere(address)
            return
        }
        guard let name = GitHub.normalized(text, login: login) else {
            if login == nil { refreshLogin() }
            setupProblem = login == nil && !text.contains("/")
                ? say("No GitHub account found. Enter the address as owner/repo, or sign in with gh auth login in Terminal.",
                      "GitHub hesabı bulunamadı. Adresi kullanıcı/repo biçiminde yazın ya da Terminal'de gh auth login ile giriş yapın.")
                : say("That isn't a valid repo address. Examples: https://github.com/owner/repo, git@gitlab.example.com:group/repo.git",
                      "Repo adresi anlaşılamadı. Örnekler: https://github.com/kullanıcı/repo, git@gitlab.ornek.com:grup/repo.git")
            return
        }
        setupProblem = nil
        busy = say("Checking GitHub…", "GitHub'a bakılıyor…")
        let current = settings.remote
        DispatchQueue.global(qos: .userInitiated).async {
            let look = GitHub.inspect(name)
            let canonical = look.name ?? name
            let same = !current.isEmpty && (current.lowercased() == canonical.lowercased()
                || (look.state == .ready && GitHub.inspect(current).name?.lowercased() == canonical.lowercased()))
            DispatchQueue.main.async {
                self.busy = nil
                switch look.state {
                case .missing:
                    self.pendingChange = RepositoryChange(name: name, current: current, exists: false)
                case .ready where current == canonical:
                    self.checkRepository()
                    self.findRepositories()
                case .ready where same || (current.isEmpty && look.ours):
                    self.install(canonical, creating: false)
                case .ready:
                    self.pendingChange = RepositoryChange(name: canonical, current: current, exists: true, ours: look.ours)
                default:
                    self.setupProblem = GitHub.problem(canonical, look.state)
                }
            }
        }
    }

    private func connectElsewhere(_ address: GitAddress) {
        setupProblem = nil
        busy = say("Checking the repo…", "Repoya bakılıyor…")
        let current = settings.remote
        let host = GitStore.hostName
        DispatchQueue.global(qos: .userInitiated).async {
            let look = Elsewhere.inspect(address, host: host)
            DispatchQueue.main.async {
                self.busy = nil
                let same = Settings(remote: current).address?.key == address.key
                switch look.state {
                case .ready where current == address.text:
                    self.checkRepository()
                case .ready where same || (current.isEmpty && look.ours):
                    self.install(address.text, creating: false)
                case .ready:
                    self.pendingChange = RepositoryChange(name: address.text, current: current, exists: true, ours: look.ours)
                default:
                    self.setupProblem = Elsewhere.problem(address, look.state)
                }
            }
        }
    }

    func setUpRepository(_ name: String) {
        install(name, creating: false)
    }

    func createRepository(_ name: String) {
        install(name, creating: true)
    }

    private func install(_ requested: String, creating: Bool) {
        guard !isSample else { return }
        guard busy == nil, progress == nil else {
            setupProblem = AppModel.syncingNow
            return
        }
        setupProblem = nil
        let elsewhere = creating ? nil : Settings(remote: requested).address
        busy = creating ? say("Creating a private GitHub repo…", "GitHub'da gizli repo açılıyor…")
            : elsewhere == nil ? say("Preparing the GitHub repo…", "GitHub reposu hazırlanıyor…") : say("Preparing the repo…", "Repo hazırlanıyor…")
        let paths = paths
        let current = settings.remote
        DispatchQueue.global(qos: .userInitiated).async {
            var vanished = false
            let result = Result<String, Error> {
                if let elsewhere {
                    let settings = Settings(remote: elsewhere.text)
                    try SyncEngine(paths: paths, settings: settings).installTemplate()
                    if current != elsewhere.text, Settings(remote: current).address?.key == elsewhere.key {
                        var renamed = paths
                        renamed.remote = elsewhere.text
                        renamed.adopt(from: paths)
                    }
                    try settings.save(paths.settingsFile)
                    return elsewhere.text
                }
                if creating { try GitHub.create(requested) }
                var look = GitHub.inspect(requested)
                for _ in 0..<3 where creating && look.state == .missing {
                    Thread.sleep(forTimeInterval: 1.5)
                    look = GitHub.inspect(requested)
                }
                if look.state == .missing, !creating {
                    vanished = true
                    throw Failure(say("\(requested) no longer exists on GitHub.", "\(requested) GitHub'da artık yok."))
                }
                let name = look.name ?? requested
                if let problem = GitHub.problem(name, look.state) { throw Failure(problem) }
                let settings = Settings(remote: name)
                try SyncEngine(paths: paths, settings: settings).installTemplate()
                if !current.isEmpty, current.lowercased() != name.lowercased(),
                   GitHub.inspect(current).name?.lowercased() == name.lowercased() {
                    var renamed = paths
                    renamed.remote = name
                    renamed.adopt(from: paths)
                }
                try settings.save(paths.settingsFile)
                return name
            }
            DispatchQueue.main.async {
                self.busy = nil
                switch result {
                case .success(let name):
                    self.settings = Settings(remote: name)
                    self.remoteLook = nil
                    self.repository = .ready
                    self.report = self.storedReport()
                    self.failure = nil
                    self.loadRows()
                    self.findRepositories()
                case .failure(let error):
                    if vanished {
                        self.pendingChange = RepositoryChange(name: requested, current: current, exists: false)
                        self.findRepositories()
                    } else {
                        self.setupProblem = error.localizedDescription
                    }
                }
            }
        }
    }

    var isSyncing: Bool { progress != nil }

    var appearsAfterRestart: Bool {
        guard claudeRunning, let arrivedAt else { return false }
        return (ClaudeApp.launchedAt ?? .distantPast) < arrivedAt
    }

    var needsRestart: Bool {
        appearsAfterRestart || (report.map { $0.recordsWaiting > 0 || $0.removalsWaiting > 0 } ?? false)
    }

    var claudeRunning: Bool {
        isSample || claudeOpen
    }

    func holds(_ account: String) -> Bool {
        claudeRunning && (heldAccount == nil || heldAccount == account)
    }

    func check() {
        guard !isSample, progress == nil, busy == nil else { return }
        refreshAccounts()
        loadRows()
        lookAtRemote()
        makePreview()
    }

    func reload() {
        guard !isSample, progress == nil, busy == nil, reloadedAt.map({ Date().timeIntervalSince($0) > 2 }) ?? true else { return }
        reloadedAt = Date()
        claudeOpen = ClaudeApp.isRunning
        settleArrival()
        refreshAccounts()
        loadRows()
    }

    func makePreview() {
        guard !isSample, progress == nil, !previewing, !settings.remote.isEmpty else { return }
        previewing = true
        let paths = paths
        let settings = settings
        var options = SyncOptions()
        options.dryRun = true
        let engine = SyncEngine(paths: paths, settings: settings, options: options)
        previewer = engine
        DispatchQueue.global(qos: .utility).async {
            let made = (try? engine.run()) != nil ? engine.preview : nil
            DispatchQueue.main.async {
                self.previewing = false
                self.previewer = nil
                guard self.settings.remote == settings.remote, self.progress == nil else { return }
                self.preview = made
                self.loadRows()
            }
        }
    }

    func lookAtRemote() {
        guard !isSample, progress == nil, remoteLook != .checking else { return }
        guard !settings.remote.isEmpty else {
            remoteLook = nil
            return
        }
        remoteLook = .checking
        let paths = paths
        let settings = settings
        DispatchQueue.global(qos: .userInitiated).async {
            let look = RemoteLook.check(paths: paths, settings: settings)
            DispatchQueue.main.async {
                guard self.settings.remote == settings.remote, self.progress == nil else {
                    if self.remoteLook == .checking { self.remoteLook = nil }
                    return
                }
                self.remoteLook = look
            }
        }
    }

    func loadRows() {
        guard !isSample else { return }
        let paths = paths
        let incoming = preview?.listed ?? [:]
        let comingOrigins = preview?.origins ?? [:]
        let comingHosts = preview?.hosts ?? [:]
        DispatchQueue.global(qos: .userInitiated).async {
            try? FileOps.ensureDirectory(paths.state)
            if let lock = try? FileLock(paths.lockFile) {
                OriginSync(paths: paths, layout: Layout(paths: paths)).refresh(host: GitStore.hostName)
                lock.release()
            }
            var rows = Assigner(paths: paths, adopts: false).rows(incoming: incoming, origins: comingOrigins, hosts: comingHosts)
            SessionSizes.attach(&rows, paths)
            let marks = (try? KeptHere(paths: paths).marks()) ?? []
            KeptHere(paths: paths).attach(&rows, marks)
            let open = AccountDirectory.openAccount(paths)
            DispatchQueue.main.async {
                self.rows = rows
                self.keptMarks = marks
                self.heldAccount = open
                self.rowsLoaded = true
                if !self.pending.isEmpty {
                    let ids = Set(rows.map(\.id))
                    var moved: [SessionCell: Bool] = [:]
                    for (cell, value) in self.pending {
                        if ids.contains(cell.row) {
                            moved[cell] = value
                        } else if let row = rows.first(where: { $0.transcripts.contains(cell.row) }) {
                            moved[SessionCell(row: row.id, account: cell.account)] = value
                        }
                    }
                    self.pending = moved
                }
                if !self.pendingArchive.isEmpty {
                    let ids = Set(rows.map(\.id))
                    var moved: [String: Bool] = [:]
                    for (row, value) in self.pendingArchive {
                        if ids.contains(row) {
                            moved[row] = value
                        } else if let found = rows.first(where: { $0.transcripts.contains(row) }) {
                            moved[found.id] = value
                        }
                    }
                    self.pendingArchive = moved
                }
            }
        }
    }

    func purge(_ rows: [SessionRow], scope: PurgeScope) {
        guard busy == nil, progress == nil, !isSample, !rows.isEmpty else { return }
        let paths = paths
        let local = settings.remote.isEmpty
        Log.use(paths.state)
        busy = say("Deleting…", "Siliniyor…")
        assignProblem = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let purger = Purger(paths: paths, layout: Layout(paths: paths))
            let placed = purger.place(rows, scope: scope, claudeRunning: ClaudeApp.isRunning)
            for request in placed.requests {
                Log.write(say("delete requested: \(request.title) · \(scope == .disk ? "files from the Macs" : "everywhere, including GitHub") · \(request.ids.count) ids", "silme istendi: \(request.title) · \(scope == .disk ? "dosyaları Mac'lerden" : "her yerden, GitHub dahil") · \(request.ids.count) kimlik"))
            }
            if local {
                let ids = Set(placed.requests.flatMap(\.ids))
                let context = RecordContext(claudeRunning: ClaudeApp.isRunning, openAccount: AccountDirectory.openAccount(paths),
                                            blocked: [], localAhead: [], remoteAhead: [])
                _ = purger.removeLocal(transcripts: ids.filter { !$0.hasPrefix("local_") }, sessions: ids.filter { $0.hasPrefix("local_") },
                                       live: LiveSessions.read(paths.liveSessions), context: context)
            } else {
                placed.requests.forEach(purger.add)
            }
            DispatchQueue.main.async {
                self.busy = nil
                if !placed.problems.isEmpty { self.assignProblem = placed.problems.joined(separator: "\n") }
                if local { self.loadRows() } else if !placed.requests.isEmpty { self.sync() }
            }
        }
    }

    func setHidden(_ account: Account, _ hidden: Bool) {
        guard busy == nil, progress == nil, !isSample else { return }
        HiddenAccounts(paths: paths).set(account.id, hidden: hidden)
        pending = pending.filter { $0.key.account != account.id }
        sessionFilter.accounts[account.id] = nil
        sessionFilter.originAccounts.remove(account.id)
        refreshAccounts()
        loadRows()
    }

    func allowSecrets(_ holds: [SecretHold]) {
        guard StatusText.canSync(self), !isSample else { return }
        AllowedSecrets(paths: paths).add(holds.flatMap(\.marks))
        sync()
    }

    func keep(_ names: Set<String>, _ kept: Bool) {
        guard busy == nil, progress == nil, !isSample else { return }
        do {
            try KeptHere(paths: paths).set(names, kept: kept)
        } catch {
            assignProblem = error.localizedDescription
        }
        check()
    }

    func cut(_ rewind: Rewind, title: String) {
        guard busy == nil, progress == nil, !isSample else { return }
        let cutter = Cutter(paths: paths, layout: Layout(paths: paths))
        Log.use(paths.state)
        Log.write(say("delete requested for a rewound message: \(title) · transcript \(rewind.transcript) · everything after byte \(rewind.keep)", "geri sarılan mesaj için silme istendi: \(title) · döküm \(rewind.transcript) · \(rewind.keep) bayttan sonrası"))
        cutter.add(rewind.cut(title: title))
        sync()
    }

    func applyPending() {
        let shown = Set(accounts.map(\.id))
        let moves = SessionMoves(accounts: accounts.map(\.id), pending: pending, archive: pendingArchive)
        let standing = Set(rows.filter { !moves.gone($0) }.map(\.id))
        pending = pending.filter { shown.contains($0.key.account) || !standing.contains($0.key.row) }
        let changes = pending.map { Assignment(row: $0.key.row, account: $0.key.account, on: $0.value) }
            .sorted { ($0.row, $0.account) < ($1.row, $1.account) }
        let archiveChanges = pendingArchive.map { ArchiveChange(row: $0.key, archived: $0.value) }.sorted { $0.row < $1.row }
        guard busy == nil, progress == nil, !isSample, !changes.isEmpty || !archiveChanges.isEmpty else { return }
        assignProblem = nil
        let paths = paths
        claudeOpen = ClaudeApp.isRunning
        heldAccount = AccountDirectory.openAccount(paths)
        let quits = changes.contains { !$0.on && holds($0.account) } || archiveChanges.contains { change in
            (rows.first(where: { $0.id == change.row })?.on.contains(where: holds) ?? false) || changes.contains { $0.row == change.row && $0.on && holds($0.account) }
        }
        let work = {
            self.busy = say("Updating session lists…", "Oturum listeleri düzenleniyor…")
            DispatchQueue.global(qos: .userInitiated).async {
                let outcome = Result { () throws -> AssignResult in
                    let assigner = Assigner(paths: paths)
                    var result = changes.isEmpty ? AssignResult() : try assigner.apply(changes, claudeRunning: ClaudeApp.isRunning)
                    if !archiveChanges.isEmpty {
                        let archived = try assigner.archive(archiveChanges, claudeRunning: ClaudeApp.isRunning)
                        result.archived += archived.archived
                        result.unarchived += archived.unarchived
                        result.problems += archived.problems
                        result.failedArchive += archived.failedArchive
                    }
                    return result
                }
                DispatchQueue.main.async {
                    self.busy = nil
                    var applied = false
                    switch outcome {
                    case .success(let result):
                        let failed = Set(result.failed)
                        for change in changes where !failed.contains(change) {
                            let cell = SessionCell(row: change.row, account: change.account)
                            if self.pending[cell] == change.on { self.pending[cell] = nil }
                        }
                        let failedArchive = Set(result.failedArchive)
                        for change in archiveChanges where !failedArchive.contains(change) {
                            if self.pendingArchive[change.row] == change.archived { self.pendingArchive[change.row] = nil }
                        }
                        if !result.problems.isEmpty { self.assignProblem = result.problems.joined(separator: "\n") }
                        applied = result.added + result.restored + result.removed + result.archived + result.unarchived > 0
                        if !quits { self.arrive(result.appeared) }
                    case .failure(let error):
                        self.assignProblem = error.localizedDescription
                    }
                    self.refreshAccounts()
                    let synced = applied && !self.settings.remote.isEmpty
                    let finish = {
                        if quits { ClaudeApp.launch() }
                        if synced, self.assignProblem == nil, let failure = self.failure { self.assignProblem = say("Sync failed: \(failure)", "Eşitlenemedi: \(failure)") }
                        self.loadRows()
                    }
                    if synced {
                        self.sync(then: finish)
                    } else {
                        finish()
                    }
                }
            }
        }
        if quits {
            quitClaude { closed in
                if closed {
                    work()
                } else {
                    self.assignProblem = AppModel.notClosed
                }
            }
        } else {
            work()
        }
    }

    var needsAttention: Bool {
        failure != nil || notice != nil || needsRestart || !(report?.problems.isEmpty ?? true) || !(report?.secrets.isEmpty ?? true) || repositoryNeedsChange || assignProblem != nil
    }

    var menuState: MenuIcon.State {
        if isSyncing || busy != nil { return .syncing }
        return needsAttention ? .attention : .idle
    }

    func title(of account: String) -> String {
        (accounts + hiddenAccounts).first { $0.id == account }?.title ?? String(account.prefix(8))
    }

    func refreshAccounts() {
        let paths = paths
        DispatchQueue.global(qos: .utility).async {
            let quick = AccountDirectory.list(paths, detect: false)
            DispatchQueue.main.async { self.take(quick) }
            guard quick.contains(where: { $0.email == nil }) else { return }
            let full = AccountDirectory.list(paths, detect: true)
            DispatchQueue.main.async { self.take(full) }
        }
    }

    private func take(_ list: [Account]) {
        accounts = list.filter { !$0.hidden }
        hiddenAccounts = list.filter(\.hidden)
    }

    func checkRepository() {
        let remote = settings.remote
        guard let name = settings.githubName else {
            repository = nil
            guard let address = settings.address, !address.isLocal else { return }
            DispatchQueue.global(qos: .utility).async {
                let open = Elsewhere.isOpen(address)
                DispatchQueue.main.async {
                    guard self.settings.remote == remote else { return }
                    self.repository = open ? .open : .ready
                }
            }
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let look = GitHub.inspect(name)
            DispatchQueue.main.async {
                guard self.settings.remote == remote else { return }
                self.repository = look.state
                if look.state == .ready, let canonical = look.name, canonical != remote, self.busy == nil, self.progress == nil {
                    self.adopt(canonical)
                }
            }
        }
    }

    private func adopt(_ canonical: String) {
        guard let lock = try? FileLock(paths.lockFile) else { return }
        defer { lock.release() }
        var renamed = paths
        renamed.remote = canonical
        renamed.adopt(from: paths)
        let next = Settings(remote: canonical)
        guard (try? next.save(paths.settingsFile)) != nil else { return }
        settings = next
        remoteLook = nil
        report = storedReport()
        loadRows()
    }

    func stopSync() {
        guard let running, !stopping else { return }
        stopping = true
        Log.write(say("the user stopped the sync", "kullanıcı eşitlemeyi durdurdu"))
        running.stop()
    }

    func openLog() {
        if let url = Log.latest {
            NSWorkspace.shared.open(url)
        } else {
            notice = say("There are no logs yet. They are created after the first sync.", "Henüz günlük yok; ilk eşitlemeden sonra oluşur")
        }
    }

    func sync(then completion: (() -> Void)? = nil) {
        guard progress == nil, !isSample else { return }
        failure = nil
        halted = false
        stopping = false
        previewer?.stop()
        preview = nil
        progress = SyncProgress()
        let engine = SyncEngine(paths: paths, settings: settings)
        running = engine
        engine.onProgress = { snapshot in
            DispatchQueue.main.async {
                if self.progress != nil { self.progress = snapshot }
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try engine.run() }
            DispatchQueue.main.async {
                self.progress = nil
                self.running = nil
                if case .failure(let error) = result, error is Stopped {
                    self.halted = true
                    self.stopping = false
                    self.refreshAccounts()
                    self.loadRows()
                    completion?()
                    return
                }
                self.stopping = false
                switch result {
                case .success(let report):
                    self.report = report
                    self.arrive(report.recordsAppeared)
                    if self.settings.isGitHub {
                        self.repository = .ready
                        self.checkRepository()
                        self.findRepositories()
                    }
                case .failure(let error):
                    self.failure = self.settings.address.map { Elsewhere.explain(error.localizedDescription, $0) } ?? error.localizedDescription
                    self.checkRepository()
                    self.findRepositories()
                }
                self.refreshAccounts()
                self.loadRows()
                self.remoteLook = nil
                self.lookAtRemote()
                self.makePreview()
                completion?()
            }
        }
    }

    private func quitClaude(_ next: @escaping (Bool) -> Void) {
        busy = say("Quitting Claude…", "Claude kapatılıyor…")
        DispatchQueue.global(qos: .userInitiated).async {
            let closed = !ClaudeApp.isRunning || ClaudeApp.quit(timeout: 90)
            DispatchQueue.main.async {
                if !closed { self.busy = nil }
                next(closed)
            }
        }
    }

    func restartClaude() {
        guard busy == nil, progress == nil, !isSample else { return }
        notice = nil
        quitClaude { closed in
            guard closed else {
                self.notice = AppModel.notClosed
                return
            }
            self.claudeOpen = ClaudeApp.isRunning
            self.settleArrival()
            guard !self.settings.remote.isEmpty else {
                self.busy = nil
                ClaudeApp.launch()
                return
            }
            self.busy = say("Processing waiting sessions…", "Bekleyen oturumlar işleniyor…")
            self.sync {
                self.busy = nil
                ClaudeApp.launch()
                self.loadRows()
            }
        }
    }

    func switchTo(_ account: Account) {
        guard busy == nil, progress == nil, !isSample else { return }
        let paths = paths
        notice = nil
        quitClaude { closed in
            guard closed else {
                self.notice = AppModel.notClosed
                return
            }
            self.busy = account.canSwitch ? say("Switching to \(account.title)…", "\(account.title) hesabına geçiliyor…") : say("Opening the sign-in page…", "Giriş sayfası açılıyor…")
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result {
                    if account.canSwitch {
                        try AccountSwitcher.switchTo(account.id, paths: paths)
                    } else {
                        try AccountSwitcher.signInPage(paths: paths)
                    }
                }
                DispatchQueue.main.async {
                    self.busy = nil
                    if case .failure(let error) = result { self.notice = error.localizedDescription }
                    ClaudeApp.launch()
                    self.refreshAccounts()
                    self.heldAccount = AccountDirectory.openAccount(paths)
                    self.loadRows()
                }
            }
        }
    }

    func reveal(_ urls: URL...) {
        urls.forEach { try? FileOps.ensureDirectory($0) }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}

enum Texts {
    private static var made: [String: DateFormatter] = [:]
    private static let lock = NSLock()

    private static func text(_ date: Date, _ format: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        let key = Language.current.rawValue + format
        if let formatter = made[key] { return formatter.string(from: date) }
        let formatter = DateFormatter()
        formatter.locale = Language.current.locale
        formatter.dateFormat = format
        made[key] = formatter
        return formatter.string(from: date)
    }

    private static func thisYear(_ date: Date) -> Bool {
        Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
    }

    static func size(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file, allowedUnits: .all, spellsOutZero: false).locale(Language.current.locale)).replacingOccurrences(of: "kB", with: "KB")
    }

    static func count(_ number: Int) -> String {
        number.formatted(.number.locale(Language.current.locale))
    }

    static func many(_ number: Int, _ one: String, _ more: String) -> String {
        "\(count(number)) \(number == 1 ? one : more)"
    }

    static func sessions(_ number: Int) -> String {
        say(many(number, "session", "sessions"), "\(count(number)) oturum")
    }

    static func messages(_ number: Int) -> String {
        say(many(number, "message", "messages"), "\(count(number)) mesaj")
    }

    static func clock(_ date: Date) -> String {
        text(date, Calendar.current.isDateInToday(date) ? "HH:mm" : "d MMM HH:mm")
    }

    static func moment(_ date: Date?) -> String {
        guard let date else { return say("unknown", "bilinmiyor") }
        return text(date, thisYear(date) ? "d MMM HH:mm" : "d MMM yyyy HH:mm")
    }

    static func day(_ milliseconds: Int64) -> String {
        guard milliseconds > 0 else { return "" }
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        return text(date, thisYear(date) ? "d MMM" : "d MMM yyyy")
    }

    static func recent(_ milliseconds: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        return milliseconds > 0 && Calendar.current.isDateInToday(date) ? text(date, "HH:mm") : day(milliseconds)
    }

    static func month(_ milliseconds: Int64) -> String {
        guard milliseconds > 0 else { return say("Unknown date", "Tarihi bilinmeyen") }
        return text(Date(timeIntervalSince1970: Double(milliseconds) / 1000), "LLLL yyyy").capitalized(with: Language.current.locale)
    }

    static func activity(_ activity: AccountActivity) -> String {
        var pieces: [String] = []
        if activity.added > 0 { pieces.append(say("\(activity.added) added", "\(activity.added) yeni oturum eklendi")) }
        if activity.updated > 0 { pieces.append(say("\(activity.updated) updated", "\(activity.updated) oturum güncellendi")) }
        if activity.removed > 0 { pieces.append(say("\(activity.removed) removed", "\(activity.removed) oturum listeden çıkarıldı")) }
        if pieces.isEmpty && activity.uploaded > 0 { pieces.append(say(many(activity.uploaded, "session record pushed", "session records pushed"), "\(activity.uploaded) oturum kaydı gönderildi")) }
        return pieces.joined(separator: " · ")
    }
}
