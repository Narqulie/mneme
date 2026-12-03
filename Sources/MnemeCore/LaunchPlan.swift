import CoreServices
import Foundation

/// How to run a platform's ROMs.
public enum Emulator: Sendable, Hashable, Codable {
    case retroArch(String)   // libretro core name, e.g. "snes9x" for snes9x_libretro.dylib
    case openEmu
    case app(String)         // a standalone emulator that opens a ROM as a document, by app name

    public var name: String {
        switch self {
        case .retroArch(let core): "RetroArch (\(core))"
        case .openEmu: "OpenEmu"
        case .app(let name): name
        }
    }
}

/// Where emulators and Moonlight are installed. Injected so tests run without them.
public struct Installed: Sendable {
    public var applications: [URL]
    public var retroArchCores: URL
    /// Finds an app by bundle id wherever Launch Services knows it.
    public var byBundleID: @Sendable (String) -> URL?
    /// Whether some app opens links with this scheme (Moonlight Enhanced builds with `moonlight-enhanced://`).
    public var opensScheme: @Sendable (String) -> Bool

    public init(applications: [URL], retroArchCores: URL, byBundleID: @escaping @Sendable (String) -> URL? = { _ in nil },
                opensScheme: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.applications = applications; self.retroArchCores = retroArchCores
        self.byBundleID = byBundleID; self.opensScheme = opensScheme
    }

    public static var system: Installed {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Installed(
            applications: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")],
            retroArchCores: home.appendingPathComponent("Library/Application Support/RetroArch/cores"),
            byBundleID: { id in
                (LSCopyApplicationURLsForBundleIdentifier(id as CFString, nil)?.takeRetainedValue() as? [URL])?.first
            },
            opensScheme: { scheme in
                URL(string: "\(scheme)://x").flatMap { LSCopyDefaultApplicationURLForURL($0 as CFURL, .all, nil)?.takeRetainedValue() } != nil
            })
    }

    public func app(_ name: String) -> URL? {
        applications.map { $0.appendingPathComponent("\(name).app") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    func core(_ name: String) -> URL? {
        let file = retroArchCores.appendingPathComponent("\(name)_libretro.dylib")
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// Moonlight Enhanced, found by its bundle id (its bundle is named MoonlightEnhanced).
    public var moonlightEnhanced: URL? { byBundleID(Moonlight.enhancedBundleID) ?? app("MoonlightEnhanced") }

    /// moonlight-qt, by bundle id: other apps named Moonlight.app do not take the `stream` command.
    public var moonlightQt: URL? { byBundleID(Moonlight.qtBundleID) }

    public func isAvailable(_ emulator: Emulator) -> Bool {
        switch emulator {
        case .retroArch(let core): app("RetroArch") != nil && self.core(core) != nil
        case .openEmu: app("OpenEmu") != nil
        case .app(let name): app(name) != nil
        }
    }

    /// The chosen emulator if it is still installed, else the platform's first installed one.
    public func emulator(for platform: GamePlatform, chosen: Emulator?) -> Emulator? {
        if let chosen, isAvailable(chosen) { return chosen }
        return platform.emulators.first(where: isAvailable)
    }
}

/// What starting a game means, worked out before anything runs so a failure can say why.
public enum LaunchPlan: Equatable, Sendable {
    case open(URL)                                  // a Mac app or executable
    case openWith(file: URL, app: URL)              // a ROM opened by a standalone emulator or OpenEmu
    case launch(app: URL, arguments: [String])      // RetroArch with a core, moonlight-qt stream: a new instance

    public enum Failure: LocalizedError, Equatable {
        case missingFile(String), noPlatform, noEmulator(String), noMoonlight
        public var errorDescription: String? {
            switch self {
            case .missingFile(let path): "The file is gone: \(path)"
            case .noPlatform: "Choose which system this game is for first."
            case .noEmulator(let platform): "No emulator for \(platform) is installed. Install RetroArch with a core for it, OpenEmu, or a standalone emulator."
            case .noMoonlight: "Streaming needs Moonlight Enhanced or Moonlight, paired with the host."
            }
        }
    }

    public static func make(kind: EntryKind, path: String, platform: String?, chosen: Emulator?,
                            installed: Installed) throws -> LaunchPlan {
        switch kind {
        case .stream:
            guard let stream = StreamAddress(path) else { throw Failure.missingFile(path) }
            // A Moonlight Enhanced that takes launch links starts the game itself. Older ones cannot be told which
            // game to start, so they open on their own home page (the host used last). moonlight-qt starts it directly.
            if let enhanced = installed.moonlightEnhanced {
                var link = URLComponents()
                link.scheme = "moonlight-enhanced"
                link.host = "launch"
                link.queryItems = [URLQueryItem(name: "host", value: stream.host), URLQueryItem(name: "app", value: stream.app)]
                if installed.opensScheme("moonlight-enhanced"), let url = link.url { return .open(url) }
                return .open(enhanced)
            }
            guard let moonlight = installed.moonlightQt else { throw Failure.noMoonlight }
            return .launch(app: moonlight, arguments: ["stream", stream.host, stream.app])
        case .steam, .heroic:
            // The launcher starts it (Steam: overlay and cloud saves); it says itself when it is missing.
            guard let url = URL(string: path), url.scheme == kind.rawValue else { throw Failure.missingFile(path) }
            return .open(url)
        case .app, .executable:
            guard FileManager.default.fileExists(atPath: path) else { throw Failure.missingFile(path) }
            return .open(URL(fileURLWithPath: path))
        case .rom:
            break
        }
        let file = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { throw Failure.missingFile(path) }
        guard let key = platform, let system = GamePlatform.named(key) else { throw Failure.noPlatform }
        switch installed.emulator(for: system, chosen: chosen) {
        case .retroArch(let core):
            return .launch(app: installed.app("RetroArch")!, arguments: ["-L", installed.core(core)!.path, path])
        case .openEmu:
            return .openWith(file: file, app: installed.app("OpenEmu")!)
        case .app(let name):
            return .openWith(file: file, app: installed.app(name)!)
        case nil:
            throw Failure.noEmulator(system.name)
        }
    }
}
