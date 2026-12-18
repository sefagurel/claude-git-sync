import AppKit
import Foundation
import Security

enum Updater {
    static let repository = "sefagurel/claude-git-sync"
    static let interval: TimeInterval = 300
    static let quietFlag = "--quiet-launch"
    private static let appName = "Claude Git Sync.app"

    struct Staged {
        var version: String
        var app: URL
    }

    static var ownTeam: String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let values = information as? [String: Any] else { return nil }
        return values[kSecCodeInfoTeamIdentifier as String] as? String
    }

    static var blocker: String? {
        let bundle = Bundle.main.bundleURL
        guard bundle.pathExtension == "app" else { return say("not running from an app bundle", "uygulama paketinden çalışmıyor") }
        guard ownTeam != nil else { return say("this build isn't signed with a Developer ID; only releases update themselves", "bu derleme Developer ID ile imzalı değil; yalnız yayınlanan sürümler kendini günceller") }
        guard !bundle.path.contains("/AppTranslocation/") else { return say("the app runs from a temporary copy; move it to Applications first", "uygulama geçici bir kopyadan çalışıyor; önce Uygulamalar klasörüne taşıyın") }
        guard FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path) else {
            return say("\(bundle.deletingLastPathComponent().path) isn't writable", "\(bundle.deletingLastPathComponent().path) klasörüne yazılamıyor")
        }
        return nil
    }

    static func newer(_ candidate: String, than current: String) -> Bool {
        let left = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let right = current.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let (a, b) = (index < left.count ? left[index] : 0, index < right.count ? right[index] : 0)
            if a != b { return a > b }
        }
        return false
    }

    static func latest() throws -> String? {
        if let forced = ProcessInfo.processInfo.environment["CGS_UPDATE_VERSION"], !forced.isEmpty { return forced }
        let output = try Shell.run("/usr/bin/curl", ["-sSI", "--max-time", "20", "https://github.com/\(repository)/releases/latest"], timeout: 30)
        for line in output.text.split(whereSeparator: \.isNewline) where line.lowercased().hasPrefix("location:") {
            guard let tag = line.split(separator: "/").last?.trimmingCharacters(in: .whitespaces), tag.hasPrefix("v") else { continue }
            return String(tag.dropFirst())
        }
        return nil
    }

    static func prepare(paths: AppPaths) throws -> Staged? {
        if let blocker { throw Failure(blocker) }
        guard let version = try latest(), newer(version, than: Log.number) else { return nil }
        Log.write(say("update: version \(version) found, downloading", "güncelleme: \(version) sürümü bulundu, indiriliyor"))
        let app = try stage(version, paths: paths)
        Log.write(say("update: \(version) downloaded and verified", "güncelleme: \(version) indirildi ve doğrulandı"))
        return Staged(version: version, app: app)
    }

    private static func folder(_ paths: AppPaths) -> URL {
        paths.state.appendingPathComponent("update", isDirectory: true)
    }

    private static func stage(_ version: String, paths: AppPaths) throws -> URL {
        let files = FileManager.default
        let work = folder(paths).appendingPathComponent(version, isDirectory: true)
        try? files.removeItem(at: work)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        let image = work.appendingPathComponent("Claude-Git-Sync-\(version).dmg")
        let source = ProcessInfo.processInfo.environment["CGS_UPDATE_URL"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "https://github.com/\(repository)/releases/download/v\(version)/Claude-Git-Sync-\(version).dmg"
        try Shell.run("/usr/bin/curl", ["-fsSL", "--max-time", "900", "-o", image.path, source], timeout: 960)
        let mount = work.appendingPathComponent("mount", isDirectory: true)
        try files.createDirectory(at: mount, withIntermediateDirectories: true)
        try Shell.run("/usr/bin/hdiutil", ["attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path], timeout: 120)
        let staged = work.appendingPathComponent(appName)
        do {
            try Shell.run("/usr/bin/ditto", [mount.appendingPathComponent(appName).path, staged.path], timeout: 300)
        } catch {
            _ = try? Shell.run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path], check: false, timeout: 60)
            throw error
        }
        _ = try? Shell.run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mount.path], check: false, timeout: 60)
        try? files.removeItem(at: image)
        try verify(staged, version: version)
        return staged
    }

    static func verify(_ app: URL, version: String) throws {
        guard let team = ownTeam, let identifier = Bundle.main.bundleIdentifier else {
            throw Failure(say("this build isn't signed, so the update can't be checked", "bu derleme imzasız; güncelleme denetlenemez"))
        }
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == identifier else {
            throw Failure(say("the downloaded app isn't Claude Git Sync", "indirilen uygulama Claude Git Sync değil"))
        }
        guard info?["CFBundleShortVersionString"] as? String == version else {
            throw Failure(say("the downloaded app isn't version \(version)", "indirilen uygulama \(version) sürümü değil"))
        }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw Failure(say("the downloaded app's signature couldn't be read", "indirilen uygulamanın imzası okunamadı"))
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else {
            throw Failure(say("the downloaded app isn't signed by the same developer (\(status))", "indirilen uygulama aynı geliştiricinin imzasını taşımıyor (\(status))"))
        }
        let assessment = try Shell.run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path], check: false, timeout: 120)
        guard assessment.status == 0 else {
            throw Failure(say("Gatekeeper didn't accept the downloaded app", "Gatekeeper indirilen uygulamayı kabul etmedi"))
        }
    }

    static func install(_ staged: Staged, paths: AppPaths) throws {
        let files = FileManager.default
        let target = Bundle.main.bundleURL
        let backup = folder(paths).appendingPathComponent("previous", isDirectory: true).appendingPathComponent(target.lastPathComponent)
        try? files.removeItem(at: backup)
        try files.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: target, to: backup)
        do {
            try files.moveItem(at: staged.app, to: target)
        } catch {
            try? files.moveItem(at: backup, to: target)
            throw error
        }
        try? files.removeItem(at: staged.app.deletingLastPathComponent())
        Log.write(say("update: \(Log.number) replaced by \(staged.version); the old app is kept at \(backup.path)",
                      "güncelleme: \(Log.number) yerine \(staged.version) kuruldu; eski uygulama \(backup.path) içinde duruyor"))
    }

    static func relaunch(showingWindow: Bool) {
        var arguments = ["-n"]
        if let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] {
            arguments += ["--env", "CFFIXED_USER_HOME=\(home)"]
        }
        arguments.append(Bundle.main.bundleURL.path)
        if !showingWindow { arguments += ["--args", quietFlag] }
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open \"$@\"", "sh"] + arguments
        try? waiter.run()
        NSApp.terminate(nil)
    }
}
