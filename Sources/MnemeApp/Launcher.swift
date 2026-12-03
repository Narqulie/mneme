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
            guard NSWorkspace.shared.open(url) else { throw Refused(path: url.path) }
            return nil
        case .openWith(let file, let app):
            return try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init())
        case .launch(let app, let arguments):
            // Through Launch Services, not as a child process: the app gets its own privacy prompts
            // (Local Network for Moonlight), and a new instance so the arguments are not dropped.
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.arguments = arguments
            configuration.createsNewApplicationInstance = true
            return try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        }
    }

    struct Refused: LocalizedError {
        let path: String
        var errorDescription: String? { "macOS would not open \(path)." }
    }
}
