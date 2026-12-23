import AppKit
import MnemeCore

enum Launcher {
    /// Carries out a plan from `LaunchPlan.make`. Apps start normally; a bare executable opens in
    /// Terminal, which is what the system does for a Unix executable.
    /// Returns the app that runs the game, for play time; nil for an executable opened in Terminal.
    static func run(_ plan: LaunchPlan) async throws -> NSRunningApplication? {
        switch plan {
        case .open(let url) where url.pathExtension == "app":
            return try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        case .open(let url):
            guard NSWorkspace.shared.open(url) else { throw Refused(url: url) }
            return nil
        case .openWith(let file, let app):
            return try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init())
        case .launch(let app, let arguments):
            // Through Launch Services, not as a child process: the app gets its own privacy prompts
            // (Local Network for Moonlight), and a new instance so the arguments are not dropped.
            if arguments.first == "stream" { await endStaleStreams() }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.arguments = arguments
            configuration.createsNewApplicationInstance = true
            return try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        }
    }

    /// Moonlight streams one session at a time: a leftover stream makes the next `stream` command do nothing.
    private static func endStaleStreams() async {
        let old = NSRunningApplication.runningApplications(withBundleIdentifier: Moonlight.bundleID)
        guard !old.isEmpty else { return }
        old.forEach { $0.terminate() }
        for _ in 0..<20 where old.contains(where: { !$0.isTerminated }) { try? await Task.sleep(for: .milliseconds(150)) }
        old.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
    }

    struct Refused: LocalizedError {
        let url: URL
        var errorDescription: String? {
            switch url.scheme {
            case "steam": "It starts through Steam, which is not installed on this Mac."
            case "heroic": "It starts through Heroic Games Launcher, which is not installed on this Mac."
            default: "macOS would not open \(url.path)."
            }
        }
    }
}
