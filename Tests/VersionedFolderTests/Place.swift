import Foundation
import Testing

@testable import VersionedFolder

/// A folder, its large files, its history and a Trash in a temporary place. They go away with the test.
final class Place: Sendable {
    let root: URL
    let folder: URL
    let large: URL
    let history: URL
    let trash: URL

    /// On another disk, when the test has one.
    init(on disk: URL? = nil) throws {
        root = URL(filePath: NSTemporaryDirectory()).appending(path: "versioned-folder-tests/\(UUID().uuidString)").resolvingSymlinksInPath()
        folder = (disk ?? root).appending(path: "Data", directoryHint: .isDirectory)
        large = root.appending(path: "Large Files", directoryHint: .isDirectory)
        history = root.appending(path: "History/1234.git", directoryHint: .isDirectory)
        trash = root.appending(path: "Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// Its titles are like "saved: +new ~changed -removed".
    var settings: VersionedFolder.Settings {
        let trash = trash
        var settings = VersionedFolder.Settings(history: history, author: "Tester") { cause, changes in
            let name = switch cause {
            case .first: "first"
            case .saved: "saved"
            case .found: "found"
            case .wentBack: "went back"
            }
            return "\(name): " + changes.map { ($0.kind == .added ? "+" : $0.kind == .removed ? "-" : "~") + $0.path }.sorted().joined(separator: " ")
        }
        settings.largeFiles = large
        settings.trash = { try FileManager.default.moveItem(at: $0, to: trash.appending(path: $0.lastPathComponent)) }
        // On a busy Mac, ten seconds can pass in any test. No version may come by itself then.
        settings.quiet = .seconds(3600)
        return settings
    }

    /// Without older versions.
    var plain: VersionedFolder.Settings {
        var settings = settings
        settings.history = nil
        return settings
    }

    func open(_ tools: Tools = Tools(), _ change: (inout VersionedFolder.Settings) -> Void = { _ in }) async throws -> VersionedFolder {
        var settings = settings
        change(&settings)
        return try await VersionedFolder.open(folder, settings: settings, tools: tools, makesIt: true)
    }

    func openPlain(_ tools: Tools = Tools()) async throws -> VersionedFolder { try await open(tools) { $0.history = nil } }

    // What someone else does, without the package.
    func put(_ text: String, in path: String) throws {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    func text(_ path: String) -> String? { try? String(contentsOf: folder.appending(path: path), encoding: .utf8) }
    func has(_ path: String) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: path).path) }
    /// Without the time in names such as "a (replaced 2026-12-29 180203)".
    var inTrash: [String] {
        get throws {
            let names = try FileManager.default.subpathsOfDirectory(atPath: trash.path)
            return names.map { $0.replacing(/\(replaced \d{4}-\d\d-\d\d \d{6}\)/, with: "(replaced)") }.sorted()
        }
    }
}

/// Runs a tool of macOS, for 30 seconds at most: `hdiutil` hung once.
@discardableResult
func shell(_ program: String, _ arguments: [String], _ environment: [String: String] = [:]) throws -> String {
    let process = Process(), output = Pipe()
    process.executableURL = URL(filePath: program)
    process.arguments = arguments
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    DispatchQueue.global().asyncAfter(deadline: .now() + 30) { if process.isRunning { process.terminate() } }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.executableLoad, userInfo: ["command": [program] + arguments]) }
    return String(decoding: data, as: UTF8.self)
}

extension URL {
    /// As "Locked" in Finder's Get Info.
    func lock(_ isLocked: Bool) throws {
        var url = self, values = URLResourceValues()
        values.isUserImmutable = isLocked
        try url.setResourceValues(values)
    }
}

extension VersionedFolder {
    func write(_ text: String, to path: String) throws(Problem) { try write(Data(text.utf8), to: path) }
    func text(_ path: String) throws(Problem) -> String? { try read(path).map { String(decoding: $0, as: UTF8.self) } }
    /// The newest is 0. One that isn't there is a failure, and no crash.
    func version(_ number: Int) throws -> Version { try #require(try versions().dropFirst(number).first) }
}

/// Waits until something is true, for 20 seconds at most.
func eventually(every pause: Duration = .milliseconds(20), _ condition: () async throws -> Bool) async throws -> Bool {
    let end = ContinuousClock.now + .seconds(20)
    while ContinuousClock.now < end {
        if try await condition() { return true }
        try await Task.sleep(for: pause)
    }
    return try await condition()
}

extension Array {
    func asyncForEach(_ body: (Element) async -> Void) async { for element in self { await body(element) } }
}
