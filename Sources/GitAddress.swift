import Foundation

struct GitAddress: Equatable {
    let text: String
    let scheme: String?
    let host: String?
    let path: String

    private init(text: String, scheme: String?, host: String?, path: String) {
        self.text = text
        self.scheme = scheme
        self.host = host
        self.path = path
    }

    init?(_ given: String) {
        let rest = given.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rest.isEmpty else { return nil }
        if rest.hasPrefix("/") || rest.hasPrefix("~/") {
            let full = rest.hasPrefix("~") ? NSString(string: rest).expandingTildeInPath : rest
            self = GitAddress(text: full, scheme: nil, host: nil, path: full)
            return
        }
        guard !rest.contains(where: \.isWhitespace) else { return nil }
        if let mark = rest.range(of: "://") {
            let kind = rest[..<mark.lowerBound].lowercased()
            let after = rest[mark.upperBound...]
            guard !kind.isEmpty, kind.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else { return nil }
            if kind == "file" {
                guard after.hasPrefix("/") else { return nil }
                self = GitAddress(text: rest, scheme: kind, host: nil, path: String(after))
                return
            }
            let cut = after.firstIndex(of: "/") ?? after.endIndex
            let name = GitAddress.host(after[..<cut])
            let tail = String(after[cut...])
            guard !name.isEmpty, tail.contains(where: { $0 != "/" }) else { return nil }
            self = GitAddress(text: rest, scheme: kind, host: name, path: tail)
            return
        }
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        if let colon = rest.firstIndex(of: ":"), colon < slash {
            let name = GitAddress.host(rest[..<colon])
            let tail = String(rest[rest.index(after: colon)...])
            guard !name.isEmpty, tail.contains(where: { $0 != "/" }) else { return nil }
            self = GitAddress(text: rest, scheme: "ssh", host: name, path: tail)
            return
        }
        let first = rest[..<slash]
        guard slash != rest.endIndex, first.contains("."), !first.hasPrefix("."), !first.hasSuffix("."),
              let found = GitAddress("https://" + rest) else { return nil }
        self = found
    }

    private static func host<Text: StringProtocol>(_ authority: Text) -> String {
        var name = String(authority)
        if let at = name.lastIndex(of: "@") { name = String(name[name.index(after: at)...]) }
        if name.hasPrefix("["), let close = name.firstIndex(of: "]") { return String(name[...close]).lowercased() }
        if let colon = name.firstIndex(of: ":") { name = String(name[..<colon]) }
        return name.lowercased()
    }

    private var authority: (user: String?, rest: String, tail: String)? {
        guard scheme != nil, host != nil, let mark = text.range(of: "://") else { return nil }
        let after = text[mark.upperBound...]
        let cut = after.firstIndex(of: "/") ?? after.endIndex
        let whole = String(after[..<cut])
        guard let at = whole.lastIndex(of: "@") else { return (nil, whole, String(after[cut...])) }
        return (String(whole[..<at]), String(whole[whole.index(after: at)...]), String(after[cut...]))
    }

    var isLocal: Bool { host == nil }
    var isWeb: Bool { scheme == "https" || scheme == "http" }
    var isGitHub: Bool { host.map { $0 == "github.com" || $0.hasSuffix(".github.com") } ?? false }

    var password: String? {
        guard let user = authority?.user, let colon = user.firstIndex(of: ":") else { return nil }
        let secret = String(user[user.index(after: colon)...])
        return secret.isEmpty ? nil : secret
    }

    var carriesPassword: Bool {
        authority?.user?.contains(":") == true
    }

    var key: String {
        var tail = path.lowercased()
        while tail.hasSuffix("/") { tail.removeLast() }
        if tail.hasSuffix(".git") { tail.removeLast(4) }
        while tail.hasPrefix("/") { tail.removeFirst() }
        return host.map { "\($0)/\(tail)" } ?? "/" + tail
    }

    var bare: String? {
        guard isWeb, let scheme, let authority else { return nil }
        return "\(scheme)://\(authority.rest)\(authority.tail)"
    }

    var shown: String {
        guard let scheme, let authority, let user = authority.user, let colon = user.firstIndex(of: ":") else { return text }
        return "\(scheme)://\(user[..<colon]):•••@\(authority.rest)\(authority.tail)"
    }
}

enum Elsewhere {
    private static let seconds: TimeInterval = 20

    static func isOpen(_ address: GitAddress) -> Bool {
        guard let bare = address.bare, let git = Shell.find("git") else { return false }
        let files = FileManager.default
        let empty = files.temporaryDirectory.appendingPathComponent("claude-git-sync-anon-\(UUID().uuidString)", isDirectory: true)
        guard (try? files.createDirectory(at: empty, withIntermediateDirectories: true)) != nil else { return false }
        defer { try? files.removeItem(at: empty) }
        let environment = [
            "HOME": empty.path, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C",
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        let arguments = ["-c", "credential.helper=", "-c", "http.emptyAuth=false", "ls-remote", "--heads", bare]
        return (try? Shell.run(git, arguments, environment: environment, check: false, timeout: seconds))?.status == 0
    }

    static func requirePrivate(_ address: GitAddress) throws {
        if isOpen(address), let text = problem(address, .open) { throw Failure(text) }
    }

    static func inspect(_ address: GitAddress, host: String) -> Inspection {
        if isOpen(address) { return Inspection(state: .open) }
        let standard = AppPaths.standard()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("claude-git-sync-look-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            let git = try GitStore(paths: AppPaths(root: standard.root, home: standard.home, state: folder), remote: address.text, host: host)
            _ = try git.peekTip()
            try git.prepare()
            guard let tip = try git.fetchTip() else { return Inspection(state: .ready, empty: true) }
            let entries = try git.rootEntries(tip)
            let ours = try entries.first { $0.name == "README.md" }.flatMap { try git.text($0.oid) }.map(GitHub.marks) == true
            let strange = GitHub.strangers(entries.map(\.name))
            return Inspection(state: !ours && !strange.isEmpty ? .foreign(strange) : .ready, ours: ours)
        } catch {
            return Inspection(state: .unknown(explain(error.localizedDescription, address)))
        }
    }

    static func explain(_ given: String, _ address: GitAddress) -> String {
        let text = address.password.map { given.replacingOccurrences(of: $0, with: "•••") } ?? given
        guard text.hasPrefix("git") else { return text }
        let has = { (words: [String]) in words.contains { text.localizedCaseInsensitiveContains($0) } }
        var hint: String?
        if has(["Host key verification failed"]) {
            hint = say("Run ssh -T git@\(address.host ?? "the-server") once in Terminal to trust this server, then try again.",
                       "Bu sunucuya güvenmek için Terminal'de bir kez ssh -T git@\(address.host ?? "sunucu") çalıştırın, sonra yeniden deneyin.")
        } else if has(["Permission denied (publickey", "Permission denied, please try again"]) {
            hint = say("This server didn't accept your SSH key. Add your public key to your account there.",
                       "Bu sunucu SSH anahtarınızı kabul etmedi. Açık anahtarınızı oradaki hesabınıza ekleyin.")
        } else if has(["Could not resolve host", "Failed to connect", "Couldn't connect", "timed out", "didn't respond within", "yanıt vermedi", "Network is unreachable", "No route to host", "Connection refused"]) {
            hint = say("Check the address, and the VPN if this server needs one.", "Adresi ve bu sunucu VPN istiyorsa VPN bağlantısını denetleyin.")
        } else if has(["Authentication failed", "could not read Username", "could not read Password", "terminal prompts disabled", "Access denied", "returned error: 401", "returned error: 403"]) {
            hint = say("git has no saved sign-in for this server. Run git ls-remote \(address.bare ?? address.text) once in Terminal and sign in; macOS keeps it in Keychain.",
                       "git'in bu sunucu için kayıtlı girişi yok. Terminal'de bir kez git ls-remote \(address.bare ?? address.text) çalıştırıp giriş yapın; macOS bunu Anahtar Zinciri'nde saklar.")
        } else if has(["not found", "does not appear to be a git repository", "could not be found", "does not exist"]) {
            hint = say("If the repo doesn't exist yet, create an empty private repo on that server first; this app can only create repos on GitHub.",
                       "Repo henüz yoksa önce o sunucuda boş ve gizli bir repo açın; bu uygulama yalnız GitHub'da repo açabilir.")
        }
        return hint.map { "\(text)\n\($0)" } ?? text
    }

    static func problem(_ address: GitAddress, _ state: RepositoryState) -> String? {
        switch state {
        case .ready: return nil
        case .open: return say("\(address.shown) can be read without signing in, so it is public. Sessions are only pushed to a private repo.",
                               "\(address.shown) giriş yapmadan okunabiliyor, yani herkese açık. Konuşmalar yalnız gizli repoya gönderilir.")
        case .foreign(let entries): return GitHub.foreignText(address.shown, entries)
        case .unknown(let text): return text
        case .missing, .readOnly, .wrongBranch: return GitHub.problem(address.shown, state)
        }
    }
}

enum Place {
    static var github = true

    static var name: String { github ? "GitHub" : say("the repo", "repo") }
    static var title: String { github ? "GitHub" : say("The repo", "Repo") }
    static var repo: String { github ? say("the GitHub repo", "GitHub reposu") : say("the repo", "repo") }
    static var on: String { github ? say("on GitHub", "GitHub'da") : say("in the repo", "repoda") }
    static var to: String { github ? say("to GitHub", "GitHub'a") : say("to the repo", "repoya") }
    static var from: String { github ? say("from GitHub", "GitHub'dan") : say("from the repo", "repodan") }
    static var with: String { github ? say("with GitHub", "GitHub'la") : say("with the repo", "repoyla") }
    static var its: String { github ? say("GitHub's", "GitHub'ın") : say("the repo's", "reponun") }

    static func follow(_ settings: Settings) {
        github = settings.address == nil
    }
}

extension String {
    var headed: String { prefix(1).uppercased() + dropFirst() }
}
