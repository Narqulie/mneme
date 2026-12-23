import Foundation
import GRDB
@testable import MnemeCore

/// One folder per test run, deleted when the run ends.
private let runFolder: URL = {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mneme tests-\(UUID().uuidString)")
    atexit { try? FileManager.default.removeItem(at: runFolder) }
    return folder
}()

/// A new path for one test. The space in it, as in ~/Library/Application Support, exercises the ATTACH URI.
func testFolder() -> URL { runFolder.appendingPathComponent(UUID().uuidString) }

/// An empty library with its catalog.
func openLibrary(in folder: URL = testFolder()) throws -> DatabasePool {
    let catalog = folder.appendingPathComponent("catalog.db")
    _ = try CatalogDatabase.openWriter(at: catalog)
    return try LibraryDatabase.open(at: folder.appendingPathComponent("library.db"), catalogURL: catalog)
}
