import Foundation

/// The folder for files that would make the history huge. In the folder of the program, a line of text stands for each, with the name that
/// the file has here. git keeps the line, and the file stays. So it is there again when someone goes back.
///
/// The line is no symbolic link, because nobody could say whether iCloud Drive syncs those.
struct LargeFiles {
    let url: URL

    // MARK: The line

    private static let ending = " (large file).txt"

    static func line(for path: String) -> String { path + ending }

    /// The file that a line stands for. Nil when it is no line.
    static func path(of line: String) -> String? {
        guard line.hasSuffix(ending) else { return nil }
        let path = line.dropLast(ending.count)
        return path.isEmpty || path.hasSuffix("/") ? nil : String(path)
    }

    /// A name can have 255 characters on macOS, and the line has a longer one than the file.
    static func fits(_ path: String) -> Bool { line(for: URL(filePath: path).lastPathComponent).utf16.count <= 255 }

    /// The file that a line names. A line that someone changed is an error: it must never lead to a file somewhere else.
    func file(in line: URL) throws -> URL {
        var text = try Data(contentsOf: line)
        if text.last == 10 { text.removeLast() }
        guard let name = String(data: text, encoding: .utf8), Self.isOurs(name) else {
            throw VersionedFolder.Problem.failed("“\(line.lastPathComponent)” doesn't name a large file.")
        }
        return url.appending(path: name, directoryHint: .notDirectory)
    }

    // MARK: The files

    func makeFolder() throws {
        do {
            let files = FileManager.default
            // A link to a disk that isn't there. macOS would call that an input/output error.
            if !files.fileExists(atPath: url.path), (try? files.destinationOfSymbolicLink(atPath: url.path)) != nil { throw POSIXError(.ENOENT) }
            try files.createDirectory(at: url, withIntermediateDirectories: true)
        } catch { throw VersionedFolder.Problem(error, about: url.path) }
    }

    /// Moves a file in, as "video 3F09A1.mov": two can have the same name.
    func take(_ file: URL, named path: String) throws -> URL {
        let name = URL(filePath: path), end = name.pathExtension.isEmpty ? "" : ".\(name.pathExtension)"
        var new: URL
        repeat {
            let id = String(format: "%d%X%04X", Int.random(in: 0...9), Int.random(in: 10...15), Int.random(in: 0...0xFFFF))
            new = url.appending(path: "\(name.deletingPathExtension().lastPathComponent) \(id)\(end)", directoryHint: .notDirectory)
        } while try Stamp(new) != nil
        try FileManager.default.moveItem(at: file, to: new)
        return new
    }

    /// All that `take` put here. What the person put here isn't ours.
    func files() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        // This leaves out the hidden files `._…`, which belong to another file.
        let names = try FileManager.default.contentsOfDirectory(atPath: url.path).filter(Self.isOurs)
        return names.map { url.appending(path: $0, directoryHint: .notDirectory) }
    }

    /// A digit, a letter and four more. So "Invoice 202612.pdf" is none of ours.
    private static func isOurs(_ name: String) -> Bool {
        name.wholeMatch(of: /[^\/]* [0-9][A-F][0-9A-F]{4}(\.[^.\/]*)?/.matchingSemantics(.unicodeScalar)) != nil
    }
}
