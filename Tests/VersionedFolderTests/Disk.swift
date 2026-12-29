import Foundation

/// A disk image, as another disk. It goes away with the test.
final class Disk: Sendable {
    let root: URL
    let url: URL

    init(_ format: String) throws {
        root = URL(filePath: NSTemporaryDirectory()).appending(path: "versioned-folder-tests/\(UUID().uuidString)")
        url = root.appending(path: "disk", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try hdiutil("create", "-size", "20m", "-fs", format, "-volname", "Test", root.appending(path: "image.dmg").path)
        try plugIn()
    }

    deinit {
        try? pull()
        try? FileManager.default.removeItem(at: root)
    }

    /// What is in the place that macOS has for temporary files on each disk.
    var temporaryItems: [String] {
        get throws {
            let place = url.appending(path: ".TemporaryItems/folders.\(getuid())/TemporaryItems")
            return try FileManager.default.contentsOfDirectory(atPath: place.path)
        }
    }

    func plugIn() throws { try hdiutil("attach", "-nobrowse", "-mountpoint", url.path, root.appending(path: "image.dmg").path) }
    func pull() throws { try hdiutil("detach", "-force", url.path) }
    private func hdiutil(_ arguments: String...) throws { try shell("/usr/bin/hdiutil", arguments + ["-quiet"]) }
}
