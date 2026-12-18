import Darwin
import Foundation

@main
enum Entry {
    static func main() {
        signal(SIGPIPE, SIG_IGN)
        let arguments = Array(CommandLine.arguments.dropFirst())
        let environment = ProcessInfo.processInfo.environment
        if arguments.first == "--cli" {
            Language.current = Language(rawValue: environment["CGS_LANG"] ?? "") ?? .turkish
            exit(CommandLineInterface.run(Array(arguments.dropFirst())))
        }
        if let flag = arguments.firstIndex(of: "--demo"), arguments.indices.contains(flag + 1) {
            SyncApp.demo = arguments[flag + 1]
            if arguments.indices.contains(flag + 2), let page = Page(rawValue: arguments[flag + 2]) {
                SyncApp.demoPage = page
            }
        }
        SyncApp.quietLaunch = arguments.contains(Updater.quietFlag)
        if let language = environment["CGS_LANG"].flatMap(Language.init(rawValue:)) { Language.current = language }
        if let state = environment["CGS_DEMO"], !state.isEmpty {
            SyncApp.demo = state
        }
        if let page = environment["CGS_PAGE"].flatMap(Page.init(rawValue:)) {
            SyncApp.demoPage = page
        }
        if SyncApp.demo == nil { Language.settleMenus() }
        SyncApp.main()
    }
}
