import Foundation

/// Steps that change what is in a folder, each with its way back. Nothing is deleted on the way.
struct Moves {
    /// An empty place on the same disk. What a version has goes there, and is deleted with it later.
    let place: URL
    /// What no version has. It is still in the folder, under another name, so not even a crash takes it.
    private(set) var renamed: [URL] = []
    private var back: [() -> Void] = []

    init(place: URL) { self.place = place }

    mutating func takeOut(_ item: URL, isKept: Bool) throws {
        let target = isKept ? place.appending(path: "\(back.count)") : Self.otherName(for: item)
        try move(item, to: target)
        if !isKept { renamed.append(target) }
    }

    /// Never replaces anything.
    mutating func move(_ item: URL, to target: URL) throws {
        try FileManager.default.moveItem(at: item, to: target)
        back.append { try? FileManager.default.moveItem(at: target, to: item) }
    }

    /// In one step, so that a crash leaves one of the two there. False when there is nothing to swap with, and on a disk that can't do it.
    mutating func swap(_ item: URL, with other: URL) -> Bool {
        let swap = { renamex_np(item.path, other.path, UInt32(RENAME_SWAP)) == 0 }
        guard swap() else { return false }
        back.append { _ = swap() }
        return true
    }

    mutating func makeFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        back.append { rmdir(folder.path) }
    }

    func takeBack() { for step in back.reversed() { step() } }

    /// Such as "video (replaced 2026-12-29 180203).mov".
    static func otherName(for item: URL) -> URL {
        let style = Date.ISO8601FormatStyle(dateTimeSeparator: .space, timeSeparator: .omitted, timeZone: .current)
        let time = Date.now.formatted(style.year().month().day().time(includingFractionalSeconds: false))
        let name = "\(item.deletingPathExtension().lastPathComponent) (replaced \(time))", end = item.pathExtension
        return item.deletingLastPathComponent().appending(path: end.isEmpty ? name : "\(name).\(end)")
    }
}
