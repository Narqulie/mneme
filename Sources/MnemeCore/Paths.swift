import CryptoKit
import Foundation

public enum MnemePaths {
    /// `~/Library/Application Support/Mneme`, or `$MNEME_HOME` when set (tests, experiments).
    public static var home: URL {
        if let override = ProcessInfo.processInfo.environment["MNEME_HOME"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mneme", isDirectory: true)
    }
    public static var catalogDB: URL { home.appendingPathComponent("catalog.db") }
    public static var libraryDB: URL { home.appendingPathComponent("library.db") }
    public static var art: URL { home.appendingPathComponent("art", isDirectory: true) }
}

/// Downloaded and chosen images, as `<sha256>.<ext>`.
enum ArtCache {
    /// Writes an image the cache does not have yet; returns its hash.
    static func store(_ data: Data, ext: String, in directory: URL) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent("\(sha).\(ext)")
        if !FileManager.default.fileExists(atPath: file.path) { try data.write(to: file, options: .atomic) }
        return sha
    }
}
