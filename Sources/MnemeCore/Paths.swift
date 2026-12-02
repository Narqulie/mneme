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
