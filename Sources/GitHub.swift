import AppKit
import Foundation

enum RepositoryState: Equatable {
    case ready
    case missing
    case open
    case readOnly
    case foreign([String])
    case wrongBranch(String)
    case unknown(String)
}

struct FoundRepository: Identifiable, Equatable {
    var name: String
    var created: Date?
    var pushed: Date?
    var host: String?
    var hasData: Bool?
    var kilobytes: Int64
    var canWrite: Bool

    var id: String { name }
}

struct Inspection: Equatable {
    var state: RepositoryState
    var name: String?
    var empty = false
    var ours = false
}

enum GitHub {
    // Both languages stay recognized so repos made before the language switch keep working.
    static let markers = ["Bu depoyu Claude Git Sync yazar", "This repo is written by Claude Git Sync"]
    static var marker: String { say(markers[1], markers[0]) }
    static func marks(_ text: String) -> Bool { markers.contains { text.contains($0) } }
    static let starterFiles: Set<String> = ["README.md", "LICENSE", ".gitignore"]
    static let ownFolders: Set<String> = ["projects", "file-history", "desktop"]
    static let identityFile = ".claude-git-sync"
    static let branch = "main"
    private static let seconds: TimeInterval = 60
    private static let hosts: Set<String> = ["github.com", "www.github.com", "ssh.github.com"]
    private static var missingGh: String {
        say("gh wasn't found. In Terminal: brew install gh, then gh auth login", "gh bulunamadı. Terminal'de: brew install gh, sonra gh auth login")
    }

    static func strangers(_ entries: [String]) -> [String] {
        entries.filter { !starterFiles.contains($0) && !ownFolders.contains($0) && $0 != identityFile }.sorted()
    }

    static func foreignText(_ repository: String, _ entries: [String]) -> String {
        say("\(repository) isn't a Claude Git Sync repo: it contains other files (\(entries.joined(separator: ", "))). Sessions won't be pushed to it; choose another repo.", "\(repository) Claude Git Sync'in reposu değil: içinde başka dosyalar var (\(entries.joined(separator: ", "))). Konuşmalar bu repoya gönderilmez; başka bir repo seçin.")
    }

    private static func graph(_ gh: String, _ query: String, _ variables: [String: String]) throws -> [String: Any] {
        var arguments = ["api", "graphql", "-f", "query=\(query)"]
        for (key, value) in variables.sorted(by: { $0.key < $1.key }) {
            arguments += ["-f", "\(key)=\(value)"]
        }
        var problem = ""
        for _ in 0..<2 {
            let output = try Shell.run(gh, arguments, check: false, timeout: seconds)
            if output.status == 0, let object = RecordRules.decode(output.data), let data = object["data"] as? [String: Any] {
                return data
            }
            problem = output.errors.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        throw Failure(say("Couldn't read your GitHub repos (\(problem.isEmpty ? "no response" : problem)). Use the refresh button to try again.", "GitHub'daki depolar okunamadı (\(problem.isEmpty ? "yanıt yok" : problem)). Yenile düğmesiyle yeniden deneyin."))
    }

    static func find(each: (([FoundRepository]) -> Void)? = nil) throws -> [FoundRepository] {
        guard let gh = Shell.find("gh") else {
            throw Failure(missingGh)
        }
        let listing = """
            query($cursor: String) { viewer { repositories(first: 20, after: $cursor, privacy: PRIVATE, orderBy: {field: PUSHED_AT, direction: DESC}) {
              pageInfo { hasNextPage endCursor }
              nodes { nameWithOwner createdAt pushedAt viewerPermission diskUsage readme: object(expression: "HEAD:README.md") { ... on Blob { text } } }
            } } }
            """
        let detail = """
            query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) {
              projects: object(expression: "HEAD:projects") { __typename }
              defaultBranchRef { target { ... on Commit { author { name } } } }
            } }
            """
        let dates = ISO8601DateFormatter()
        let ordered = { (list: [FoundRepository]) in
            list.sorted { first, second in
                let (one, two) = (first.hasData != false, second.hasData != false)
                if one != two { return one }
                return (first.pushed ?? .distantPast) > (second.pushed ?? .distantPast)
            }
        }
        var found: [FoundRepository] = []
        var cursor: String?
        repeat {
            let data = try graph(gh, listing, cursor.map { ["cursor": $0] } ?? [:])
            guard let list = (data["viewer"] as? [String: Any])?["repositories"] as? [String: Any] else {
                throw Failure(say("Unexpected response from GitHub", "GitHub'dan beklenmeyen yanıt"))
            }
            for case let node as [String: Any] in list["nodes"] as? [Any] ?? [] {
                guard let name = node["nameWithOwner"] as? String,
                      let text = (node["readme"] as? [String: Any])?["text"] as? String, marks(text) else { continue }
                let pieces = name.split(separator: "/").map(String.init)
                let extra = pieces.count == 2 ? (try? graph(gh, detail, ["owner": pieces[0], "name": pieces[1]]))?["repository"] as? [String: Any] : nil
                let commit = (extra?["defaultBranchRef"] as? [String: Any])?["target"] as? [String: Any]
                found.append(FoundRepository(
                    name: name,
                    created: (node["createdAt"] as? String).flatMap(dates.date(from:)),
                    pushed: (node["pushedAt"] as? String).flatMap(dates.date(from:)),
                    host: (commit?["author"] as? [String: Any])?["name"] as? String,
                    hasData: extra.map { $0["projects"] is [String: Any] },
                    kilobytes: (node["diskUsage"] as? NSNumber)?.int64Value ?? 0,
                    canWrite: ["ADMIN", "MAINTAIN", "WRITE"].contains(node["viewerPermission"] as? String ?? "")))
            }
            each?(ordered(found))
            let page = list["pageInfo"] as? [String: Any]
            cursor = page?["hasNextPage"] as? Bool == true ? page?["endCursor"] as? String : nil
        } while cursor != nil
        return ordered(found)
    }

    static func login() -> String? {
        guard let gh = Shell.find("gh"), let output = try? Shell.run(gh, ["api", "user", "--jq", ".login"], check: false, timeout: 30),
              output.status == 0, !output.text.isEmpty else { return nil }
        return output.text
    }

    static func commit(_ repository: String, _ sha: String) -> (name: String, date: Date)? {
        guard let gh = Shell.find("gh"),
              let output = try? Shell.run(gh, ["api", "repos/\(repository)/commits/\(sha)", "--jq", "[.commit.author.name, .commit.author.date] | @tsv"],
                                          check: false, timeout: 20),
              output.status == 0 else { return nil }
        let fields = output.text.split(separator: "\t")
        guard fields.count == 2, let date = ISO8601DateFormatter().date(from: String(fields[1])) else { return nil }
        return (String(fields[0]), date)
    }

    static func inspect(_ repository: String) -> Inspection {
        guard let gh = Shell.find("gh") else { return Inspection(state: .unknown(missingGh)) }
        let pieces = repository.split(separator: "/").map(String.init)
        guard pieces.count == 2 else { return Inspection(state: .unknown(say("That isn't a valid repo name: \(repository)", "Repo adı anlaşılamadı: \(repository)"))) }
        let query = """
            query($owner: String!, $name: String!) { repository(owner: $owner, name: $name) {
              nameWithOwner isEmpty isPrivate viewerPermission defaultBranchRef { name }
              readme: object(expression: "HEAD:README.md") { ... on Blob { text } }
              root: object(expression: "HEAD:") { ... on Tree { entries { name } } }
            } }
            """
        let output: CommandOutput
        do {
            output = try Shell.run(gh, ["api", "graphql", "-f", "query=\(query)", "-f", "owner=\(pieces[0])", "-f", "name=\(pieces[1])"], check: false, timeout: seconds)
        } catch {
            return Inspection(state: .unknown(error.localizedDescription))
        }
        let object = RecordRules.decode(output.data)
        let found = (object?["data"] as? [String: Any])?["repository"] as? [String: Any]
        guard output.status == 0, let found else {
            let errors = object?["errors"] as? [[String: Any]] ?? []
            if errors.contains(where: { $0["type"] as? String == "NOT_FOUND" }) || output.errors.contains("Could not resolve to a Repository") {
                return Inspection(state: .missing)
            }
            let text = output.errors.trimmingCharacters(in: .whitespacesAndNewlines)
            return Inspection(state: .unknown(text.isEmpty ? say("Couldn't reach GitHub", "GitHub'a ulaşılamadı") : text))
        }
        let name = found["nameWithOwner"] as? String ?? repository
        let empty = found["isEmpty"] as? Bool == true
        let ours = ((found["readme"] as? [String: Any])?["text"] as? String).map(marks) == true
        let entries = ((found["root"] as? [String: Any])?["entries"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        let defaultBranch = (found["defaultBranchRef"] as? [String: Any])?["name"] as? String
        let state: RepositoryState
        if found["isPrivate"] as? Bool != true {
            state = .open
        } else if !["ADMIN", "MAINTAIN", "WRITE"].contains(found["viewerPermission"] as? String ?? "") {
            state = .readOnly
        } else if !empty, let defaultBranch, defaultBranch != branch {
            state = .wrongBranch(defaultBranch)
        } else if !ours, !strangers(entries).isEmpty {
            state = .foreign(strangers(entries))
        } else {
            state = .ready
        }
        return Inspection(state: state, name: name, empty: empty, ours: ours)
    }

    static func state(_ repository: String) -> RepositoryState {
        inspect(repository).state
    }

    static func isAddress(_ text: String) -> Bool {
        let lowered = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered.contains("github.com") && (lowered.contains("://") || lowered.hasPrefix("git@") || lowered.hasPrefix("github.com") || lowered.hasPrefix("www.github.com"))
    }

    static func normalized(_ text: String, login: String?) -> String? {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var hosted = false
        if let scheme = rest.range(of: "://") {
            rest = String(rest[scheme.upperBound...])
            hosted = true
        } else if rest.lowercased().hasPrefix("git@") {
            rest = String(rest.dropFirst(4))
            if let colon = rest.firstIndex(of: ":") { rest.replaceSubrange(colon...colon, with: "/") }
            hosted = true
        } else if rest.lowercased().hasPrefix("github.com") || rest.lowercased().hasPrefix("www.github.com") {
            hosted = true
        }
        if hosted {
            let slash = rest.firstIndex(of: "/") ?? rest.endIndex
            if let at = rest[..<slash].lastIndex(of: "@") { rest = String(rest[rest.index(after: at)...]) }
            let cut = rest.firstIndex(of: "/") ?? rest.endIndex
            let host = rest[..<cut].lowercased().split(separator: ":").first.map(String.init) ?? ""
            guard hosts.contains(host) else { return nil }
            rest = String(rest[cut...].prefix { $0 != "?" && $0 != "#" })
        }
        var pieces = rest.split(separator: "/").map(String.init)
        if hosted { pieces = Array(pieces.prefix(2)) }
        if let last = pieces.last, last.hasSuffix(".git") { pieces[pieces.count - 1] = String(last.dropLast(4)) }
        if !hosted, pieces.count == 1, let login { pieces = [login, pieces[0]] }
        let allowed = { (piece: String) in
            !piece.isEmpty && !piece.allSatisfy({ $0 == "." })
                && piece.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
        }
        return pieces.count == 2 && pieces.allSatisfy(allowed) ? "\(pieces[0])/\(pieces[1])" : nil
    }

    static func problem(_ repository: String, _ state: RepositoryState) -> String? {
        switch state {
        case .ready: return nil
        case .missing: return say("There's no repo named \(repository) on GitHub. Connect to an existing repo in Settings or fix the name.", "GitHub'da \(repository) adında bir repo yok. Ayarlar'dan var olan bir depoya bağlanın ya da adı düzeltin.")
        case .open: return say("\(repository) is a public repo. Sessions are only pushed to a private repo.", "\(repository) herkese açık bir repo. Konuşmalar yalnız gizli repoya gönderilir.")
        case .readOnly: return say("You don't have write access to \(repository).", "\(repository) reposuna yazma izniniz yok.")
        case .foreign(let entries): return foreignText(repository, entries)
        case .wrongBranch(let name): return say("The default branch of \(repository) is '\(name)'. Claude Git Sync only uses the '\(branch)' branch; choose another repo.", "\(repository) reposunun varsayılan dalı '\(name)'. Claude Git Sync yalnız '\(branch)' dalını kullanır; başka bir repo seçin.")
        case .unknown(let text): return text
        }
    }

    static func requireUsable(_ repository: String) throws {
        if let text = problem(repository, state(repository)) { throw Failure(text) }
    }

    static func create(_ repository: String) throws {
        guard let gh = Shell.find("gh") else {
            throw Failure(missingGh)
        }
        try Shell.run(gh, ["repo", "create", repository, "--private", "--description", "Claude Git Sync: konuşma parçaları"], timeout: 90)
    }
}

enum ClaudeApp {
    static let bundleID = "com.anthropic.claudefordesktop"

    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    static var launchedAt: Date? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).compactMap(\.launchDate).min()
    }

    static func quit(timeout: TimeInterval) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { _ = $0.terminate() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if !isRunning { return true }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return !isRunning
    }

    static func launch() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
