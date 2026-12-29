import Foundation

/// A folder of files that one program at a time reads and writes, with its older versions in git.
///
/// Every method of this actor runs from its start to its end without a pause, on a queue of its own. So nothing is written while git reads
/// the files. Never put an `await` into one: another call would get in there. The queue is there because macOS can hold the first access
/// until the person has answered its question, and Swift's own threads must not wait for that.
public actor VersionedFolder {
    /// The folder itself, also when the program gave a link to it.
    public nonisolated let url: URL
    /// Why the last version couldn't be made. The files are saved all the same.
    public private(set) var historyProblem: HistoryProblem?

    private let settings: Settings
    private let tools: Tools
    private let large: LargeFiles?
    private let queue = DispatchSerialQueue(label: "VersionedFolder")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Nil when the folder is closed.
    private var lock: FolderLock?
    private var history: History?
    /// What the files were when this program changed them, or when git read them, by path.
    private var seen: [String: Stamp] = [:]
    /// What changed since the newest version, as far as this program knows.
    private var waiting: Set<String> = []
    /// Those of `waiting` and `leftOut` that someone else changed.
    private var foreign: Set<String> = []
    private var waitingSince: ContinuousClock.Instant?
    /// What the newest version doesn't have, because it is too large or can't be read, or because it is another repository.
    private var leftOut: Set<String> = []
    /// Whether a version has what was in the folder when it was opened.
    private var isCaughtUp = false
    private var timer: Task<Void, Never>?

    private init(url: URL, settings: Settings, tools: Tools) {
        (self.url, self.settings, self.tools) = (url, settings, tools)
        large = settings.largeFiles.map(LargeFiles.init)
    }

    // MARK: Opening and closing

    /// Opens a folder that is there. It never makes one, because an empty folder would look as if all data were gone.
    ///
    /// What changed since the last time gets a version before the program's first change, at the latest after the quiet time. So git
    /// doesn't hold up a program that reads its files at the start.
    public static func open(_ folder: URL, settings: Settings) async throws(Problem) -> VersionedFolder {
        try await open(folder, settings: settings, tools: Tools(), makesIt: false)
    }

    /// Makes the folder when it isn't there, and opens it.
    public static func create(_ folder: URL, settings: Settings) async throws(Problem) -> VersionedFolder {
        try await open(folder, settings: settings, tools: Tools(), makesIt: true)
    }

    static func open(_ folder: URL, settings: Settings, tools: Tools, makesIt: Bool) async throws(Problem) -> VersionedFolder {
        // macOS lists no files for a link, and that would look as if all data were gone.
        let opened = VersionedFolder(url: folder.resolvingSymlinksInPath(), settings: settings, tools: tools)
        try await opened.start(makesIt: makesIt)
        return opened
    }

    private func start(makesIt: Bool) throws(Problem) {
        do {
            if makesIt { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
            let lock = try FolderLock(url)
            // No version has what is behind a link. So of those files, only the ones that this program writes are known.
            for path in try paths(below: "", asOnDisk: true) { seen[path] = try? stamp(path) }
            self.lock = lock
        } catch { throw .init(opening: error) }
        guard let repository = settings.history else { return }
        history = History(repository: repository, folder: url, settings: settings, tools: tools)
        schedule(at: tools.now() + settings.quiet)
    }

    /// Makes a version of what waits, and gives the folder back. A program that can't wait for git can just end: then git still finishes
    /// what it does, and the next start makes the version.
    public func close() {
        guard lock != nil else { return }
        record()
        timer?.cancel()
        (timer, history, lock) = (nil, nil, nil)
    }

    // MARK: Files

    /// All files below a folder, or in the whole one, with their paths. Sorted.
    public func files(in path: String = "") throws(Problem) -> [String] {
        if path.isEmpty { try checkIsOpen() } else { try check(path) }
        return Set(try paths(below: path).map(name)).sorted()
    }

    /// Where a file is, to open it in another app. A large one isn't in the folder. Nil when there is no such file.
    public func url(of path: String) throws(Problem) -> URL? {
        try check(path)
        if try stamp(path) != nil { return location(of: path) }
        guard let large, try stamp(LargeFiles.line(for: path)) != nil else { return nil }
        return try onDisk(path) { try large.file(in: location(of: LargeFiles.line(for: path))) }
    }

    /// Nil when there is no such file.
    public func read(_ path: String) throws(Problem) -> Data? {
        guard let file = try url(of: path) else { return nil }
        return try onDisk(path) { try Data(contentsOf: file) }
    }

    /// A crash leaves the old file or the new one, never half of one.
    public func write(_ data: Data, to path: String) throws(Problem) {
        try check(path)
        try save(data, to: path)
        dropLine(of: path)
    }

    private func save(_ data: Data, to path: String) throws(Problem) {
        let place = try makePlace(for: path)
        defer { try? FileManager.default.removeItem(at: place) }
        let new = place.appending(path: "new", directoryHint: .notDirectory)
        try onDisk(path) {
            try data.write(to: new)
            try Self.bringToDisk(new)
        }
        try replace(path, with: new)
    }

    /// Copies a file into the folder, and gives its size. Meanwhile, other calls go on.
    ///
    /// With more bytes than `largeOver` or `Settings.largestFile`, it goes to the folder for large files, if there is one. It is read, listed,
    /// removed and brought back like any other. But no version has what it was before someone changed it there.
    @discardableResult
    public nonisolated func copy(_ source: URL, to path: String, largeOver: Int64 = .max) async throws(Problem) -> Int64 {
        try await check(path)
        let (folder, copyItem) = (location(of: path).deletingLastPathComponent(), tools.copyItem)
        let limit = min(largeOver, settings.largestFile)
        let large = LargeFiles.fits(path) ? large : nil
        let copied = await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(returning: Result { try Self.copy(source, near: folder, or: large, over: limit, with: copyItem) })
            }
        }
        do { return try await take(copied.get(), to: path) } catch { throw .init(error, about: source.path) }
    }

    /// Takes a file or a folder away, with everything in it. If a version doesn't have all of it, it goes to the Trash. A large file stays for
    /// the older versions, if there can be any. It is no error when there is nothing.
    public func remove(_ path: String) throws(Problem) {
        try check(path)
        // The line first: a crash must not bring back what a small file has replaced.
        if large != nil { try takeAway(LargeFiles.line(for: path)) }
        try takeAway(path)
    }

    private func takeAway(_ path: String) throws(Problem) {
        guard let there = try stamp(path) else { return }
        let item = location(of: path)
        let files = there.isFolder ? try paths(below: path, asOnDisk: true) : [path]
        if unkept(files).isEmpty {
            // Out of the folder in one step, so that a crash can't leave half of it.
            let place = try makePlace(for: path)
            defer { Self.delete(place) }
            try onDisk(path) { try FileManager.default.moveItem(at: item, to: place.appending(path: "old")) }
        } else {
            if !canHaveVersions { gather(files) }
            // A line alone is gone now. Its file comes next: see `remove`.
            if try stamp(path) != nil { try discard(item, keepsIt: false) }
        }
        changed(files)
    }

    // MARK: Versions

    /// Makes a version now, and doesn't wait for a quiet moment. `historyProblem` tells when that wasn't possible.
    public func makeVersion() { record() }

    /// The newest first. Those of the branch in use, unless another one is given.
    public func versions(on branch: Branch? = nil) throws(Problem) -> [Version] {
        try checkIsOpen()
        guard history != nil else { return [] }
        return try inHistory { () throws(HistoryProblem) in try history!.versions(on: branch?.id) }
    }

    /// By name. There is only `main`, unless the person has made others with git.
    public func branches() throws(Problem) -> [Branch] {
        try checkIsOpen()
        guard history != nil else { return [] }
        return try inHistory { () throws(HistoryProblem) in try history!.branches() }
    }

    /// Makes the folder what it was. What is there now gets a version first, and going back makes one too. So nothing is lost, and the
    /// person can go forward again. When it fails, the folder is what it was before.
    public func goBack(to version: Version) throws(Problem) {
        try checkIsOpen()
        guard history != nil else { throw .failed("There are no older versions.") }
        guard record() else { throw historyProblem.map(Problem.history) ?? .notFound }
        let (coming, going) = try differences(to: version)
        let place = try onDisk(url.path) { try Self.makePlace(near: url) }, new = place.appending(path: "new")
        defer { Self.delete(place) }
        // All of it is there before anything changes: git stops halfway when the disk is full, or when a file is locked.
        try inHistory { () throws(HistoryProblem) in try history!.write(coming, of: version.id, to: new) }
        var moves = Moves(place: place)
        do throws(Problem) {
            try exchange(going, for: coming, in: new, with: &moves)
            try inHistory { () throws(HistoryProblem) in try history!.reset(to: version.id) }
        } catch {
            moves.takeBack()
            throw error
        }
        // Where there is no Trash, they stay in the folder.
        for item in moves.renamed { try? settings.trash(item) }
        changed(coming + going)
        // A link that came back can lead to a file of the same name. That one isn't known.
        for path in going { seen[path] = nil }
        record(because: .wentBack(version.date))
    }

    /// Takes all older versions away, on every branch, and starts anew with what is in the folder now.
    /// The large files that only they had go to the Trash.
    public func deleteOlderVersions() throws(Problem) {
        try checkIsOpen()
        if history != nil {
            try inHistory { () throws(HistoryProblem) in try history!.erase() }
            isCaughtUp = false
            record()
        }
        try discardUnusedLargeFiles()
    }

    // MARK: How versions are made

    /// Makes a version of everything that changed, or only of some files. False when that isn't possible now.
    @discardableResult
    private func record(only: Set<String>? = nil, because cause: Cause? = nil) -> Bool {
        // Without the folder, git would find that everything was deleted.
        guard history != nil, let lock, lock.isStill(at: url) else { return false }
        do throws(HistoryProblem) {
            let staged = try history!.stage(only: only)
            for (path, stamp) in staged.stamps {
                // git finds what was left out again each time, also when nobody changed it. The first time, nobody can say.
                let isNews = !isCaughtUp || !staged.leftOut.contains(path)
                if stamp != seen[path] || isNews && !waiting.contains(path) { foreign.insert(path) }
                waiting.insert(path)
                seen[path] = stamp
            }
            if !staged.changes.isEmpty {
                let isFound = staged.changes.contains { foreign.contains($0.path) }
                try history!.commit(settings.title(cause ?? (staged.isFirst ? .first : isFound ? .found : .saved), named(staged.changes)))
            }
            if let only {
                leftOut = leftOut.subtracting(only).union(staged.leftOut)
                waiting.subtract(only)
            } else {
                (leftOut, waiting, waitingSince, isCaughtUp) = (staged.leftOut, [], nil, true)
                timer?.cancel()
            }
            foreign.formIntersection(waiting.union(leftOut))
            historyProblem = nil
            return true
        } catch {
            (historyProblem, waitingSince) = (error, nil)
            return false
        }
    }

    private func changed(_ paths: [String]) {
        for path in paths { seen[path] = try? stamp(path) }
        guard history != nil else { return }
        waiting.formUnion(paths)
        foreign.subtract(paths)
        let now = tools.now(), since = waitingSince ?? now
        waitingSince = since
        schedule(at: min(now + settings.quiet, since + settings.longest))
    }

    private func schedule(at time: ContinuousClock.Instant) {
        timer?.cancel()
        timer = Task { [weak self, sleep = tools.sleep] in
            await sleep(time)
            if !Task.isCancelled { await self?.timeIsUp() }
        }
    }

    private func timeIsUp() {
        if lock != nil, !record() { schedule(at: tools.now() + settings.longest) }
    }

    // MARK: What nobody may lose

    /// Puts a file in its place, in one step. What someone else wrote there gets a version before that, or goes to the Trash.
    private func replace(_ path: String, with new: URL) throws(Problem) {
        try checkHasPlace(path)
        let file = location(of: path)
        // The first change waits for a version of what was there when the folder was opened. When git has failed, it goes on without.
        if history != nil, !isCaughtUp, historyProblem == nil { record() }
        if let there = try stamp(path) {
            // Without that version, nobody can say whether someone changed the file while the folder was closed.
            let isUnsure = !isCaughtUp && canHaveVersions && !waiting.contains(path)
            if isUnsure || (there != seen[path] || foreign.contains(path)) && !unkept([path]).isEmpty { try discard(file, keepsIt: true) }
        }
        try onDisk(path) {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard rename(new.path(percentEncoded: false), file.path(percentEncoded: false)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        changed([path])
    }

    /// Makes a version of these files when their latest content isn't in one yet. Gives those that no version has after that.
    private func unkept(_ paths: [String]) -> Set<String> {
        guard history != nil else { return Set(paths) }
        let missing = Set(paths.filter { waiting.contains($0) || (try? stamp($0)) != seen[$0] })
        if !isCaughtUp || !missing.isEmpty {
            guard record(only: isCaughtUp ? missing : nil) else { return Set(paths) }
        }
        guard let kept = try? history!.files() else { return Set(paths) }
        return Set(paths.filter { leftOut.contains($0) || !kept.contains($0) })
    }

    /// The files that an older version has, and those that it doesn't have.
    private func differences(to version: Version) throws(Problem) -> (coming: [String], going: [String]) {
        let changes = try inHistory { () throws(HistoryProblem) in try history!.changes(since: version.id) }
        var going = Set(changes.filter { $0.kind == .added }.map(\.path)), coming = Set(changes.map(\.path)).subtracting(going)
        if !leftOut.isEmpty {
            // git doesn't say that these are different.
            let files = try inHistory { () throws(HistoryProblem) in try history!.files(in: version.id) }
            coming.formUnion(leftOut.intersection(files))
            // The version has a large file here, and only its line of text. Next to that line, this file would count: see `url`.
            if large != nil { going.formUnion(leftOut.filter { !files.contains($0) && files.contains(LargeFiles.line(for: $0)) }) }
        }
        return (coming.sorted(), going.sorted())
    }

    /// Takes files out of the folder, and puts others in.
    private func exchange(_ going: [String], for coming: [String], in new: URL, with moves: inout Moves) throws(Problem) {
        let read = try inHistory { () throws(HistoryProblem) in try history!.files() }
        func isKept(_ path: String) -> Bool { read.contains(path) && !leftOut.contains(path) && (try? stamp(path)) == seen[path] }
        func takeOut(_ path: String) throws(Problem) {
            guard let there = try stamp(path) else { return }
            let files = there.isFolder ? try paths(below: path, asOnDisk: true) : [path]
            try onDisk(path) { try moves.takeOut(location(of: path), isKept: files.allSatisfy(isKept)) }
        }
        // A folder where a file comes back goes as one, with all that is in it. Of a large file, only the line comes back.
        for path in coming.map(name) where try stamp(path)?.isFolder == true { try takeOut(path) }
        for path in going { try takeOut(path) }
        // The deepest first. One that comes back can have other capitals in its name.
        for folder in Set(going.flatMap(Self.folders)).sorted(by: >) where isEmpty(folder) { try takeOut(folder) }
        var ready: Set<String> = []
        for path in coming {
            for folder in Self.folders(of: path) where ready.insert(folder).inserted {
                // Something else can be there: a file, a link, or another repository.
                if try stamp(folder)?.isFolder == true, !leftOut.contains(folder) { continue }
                try takeOut(folder)
                try onDisk(folder) { try moves.makeFolder(location(of: folder)) }
            }
            let file = new.appending(path: path, directoryHint: .notDirectory), item = location(of: path)
            try onDisk(path) { try Self.bringToDisk(file) }
            if isKept(path), moves.swap(file, with: item) { continue }
            try takeOut(path)
            try onDisk(path) { try moves.move(file, to: item) }
        }
    }

    /// Those that a path goes through: "a" and "a/b" for "a/b/c".
    private static func folders(of path: String) -> [String] {
        path.indices.filter { path[$0] == "/" }.map { String(path[..<$0]) }
    }

    /// Whether at most macOS's own files are in a folder.
    private func isEmpty(_ folder: String) -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: location(of: folder).path))?.allSatisfy(isOfMacOS) == true
    }

    /// Puts something in the Trash. Not every disk has one: there, it stays in the folder under another name, or is deleted.
    private func discard(_ item: URL, keepsIt: Bool) throws(Problem) {
        do { try settings.trash(item) } catch {
            let hasNoTrash = (error as? CocoaError)?.code == .featureUnsupported
            guard keepsIt || hasNoTrash else { throw .init(error) }
            try onDisk(item.lastPathComponent) {
                guard keepsIt else { return try FileManager.default.removeItem(at: item) }
                try FileManager.default.moveItem(at: item, to: Moves.otherName(for: item))
            }
        }
    }

    // MARK: Large files

    /// Until a small file in the same place is gone, that one is the file. So a crash leaves the old one or the new one here too.
    private func takeLarge(_ copy: URL, into large: LargeFiles, for path: String) throws(Problem) {
        try checkHasPlace(path)
        let line = LargeFiles.line(for: path), old = largeFile(at: path)
        let new = try onDisk(path) { try large.take(copy, named: path) }
        do throws(Problem) {
            try save(Data("\(new.lastPathComponent)\n".utf8), to: line)
            try takeAway(path)
        } catch {
            if largeFile(at: path) == new {
                try? FileManager.default.removeItem(at: location(of: line))
                changed([line])
            }
            try? FileManager.default.removeItem(at: new)
            throw error
        }
        if !canHaveVersions, let old { try? discard(old, keepsIt: false) }
    }

    /// A small file has taken the place of a large one. If this fails, nothing is wrong: a line next to its file means nothing.
    private func dropLine(of path: String) {
        let line = LargeFiles.line(for: path)
        guard large != nil, (try? stamp(line)) != nil else { return }
        if !canHaveVersions, let old = largeFile(at: path) { try? discard(old, keepsIt: false) }
        try? takeAway(line)
    }

    /// Nobody can go back. So large files take the places of their lines, and a note can be put back from the Trash as one.
    private func gather(_ files: [String]) {
        for line in files {
            guard let path = LargeFiles.path(of: line), (try? stamp(path)) == nil, let file = largeFile(at: path) else { continue }
            // One that can't be moved stays where it is, and its line still leads to it.
            guard (try? FileManager.default.moveItem(at: file, to: location(of: path))) != nil else { continue }
            try? FileManager.default.removeItem(at: location(of: line))
        }
    }

    private func discardUnusedLargeFiles() throws(Problem) {
        guard let large else { return }
        var used: Set<String> = []
        for path in try paths(below: "") {
            // A line that can't be read ends this, and so does a link that leads nowhere now: there can be lines behind it. Their files would look
            // as if nobody needed them.
            if try stamp(path)?.isLink == true { _ = try onDisk(path) { try Stamp(location(of: path), followsLink: true) } }
            guard LargeFiles.path(of: path) != nil else { continue }
            let file = try onDisk(path) { try large.file(in: location(of: path)) }
            used.insert(file.lastPathComponent.lowercased())
        }
        for file in try onDisk(large.url.path, large.files) where !used.contains(file.lastPathComponent.lowercased()) {
            try discard(file, keepsIt: false)
        }
    }

    private var canHaveVersions: Bool { history?.exists == true }

    /// Nil when there is no line, or when it was damaged.
    private func largeFile(at path: String) -> URL? { large.flatMap { try? $0.file(in: location(of: LargeFiles.line(for: path))) } }

    /// The name that a program knows.
    private func name(_ path: String) -> String { large == nil ? path : LargeFiles.path(of: path) ?? path }

    /// When a small file became a large one, git sees two changes.
    private func named(_ changes: [Change]) -> [Change] {
        Dictionary(changes.map { (name($0.path), $0.kind) }) { _, _ in .changed }.map { .init(path: $0, kind: $1) }.sorted { $0.path < $1.path }
    }

    // MARK: Paths

    private func checkIsOpen() throws(Problem) {
        guard let lock else { throw .closed }
        // The folder isn't made again: its other files would be missing.
        guard lock.isStill(at: url) else { throw .notFound }
    }

    private func check(_ path: String) throws(Problem) {
        try checkIsOpen()
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if parts.contains(where: { ["", ".", "..", ".git"].contains($0.lowercased()) }) { throw .badPath(path) }
        if large != nil, LargeFiles.path(of: path) != nil { throw .badPath(path) }
    }

    /// A file never takes the place of a folder, and nothing fits below a file. macOS sees only small files there, and no large ones.
    private func checkHasPlace(_ path: String) throws(Problem) {
        // A link to a folder counts as the folder.
        let file = location(of: path), there = try? Stamp(file, followsLink: true)
        if there?.isFolder == true { throw .failed("“\(file.lastPathComponent)” is a folder.") }
        for folder in Self.folders(of: path) {
            let item = location(of: folder), above = try? Stamp(item, followsLink: true)
            if above.map({ !$0.isFolder }) ?? (largeFile(at: folder) != nil) { throw .failed("“\(item.lastPathComponent)” is a file.") }
        }
    }

    private nonisolated func location(of path: String) -> URL { url.appending(path: path, directoryHint: .notDirectory) }
    private func stamp(_ path: String) throws(Problem) -> Stamp? { try onDisk(name(path)) { try Stamp(location(of: path)) } }

    /// All files, also those behind a link to a folder: macOS lists none there. A folder that can't be read is an error, because its files must
    /// not look as if they were gone.
    ///
    /// As they are on the disk, a link counts as itself, and each `.git` is in the list too. No version has that.
    private func paths(below path: String, asOnDisk: Bool = false) throws(Problem) -> [String] {
        let start = path.isEmpty ? url : location(of: path)
        guard try onDisk(start.path, { try Stamp(start, followsLink: true) })?.isFolder == true else { return [] }
        var failure: (any Error)?
        let found = FileManager.default.enumerator(
            at: start.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: .producesRelativePathURLs
        ) {
            failure = $1
            return false
        }
        var paths: [String] = []
        while let item = found?.nextObject() as? URL {
            let kind = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            let path = path.isEmpty ? item.relativePath : "\(path)/\(item.relativePath)"
            if item.lastPathComponent == ".git" {
                // The package's own is a file. After a file, macOS would skip the next folder.
                if kind?.isDirectory == true { found?.skipDescendants() }
                if asOnDisk { paths.append(path) }
            } else if kind?.isDirectory == true || isOfMacOS(item.lastPathComponent) {
                continue
            } else if !asOnDisk, kind?.isSymbolicLink == true, leadsOn(path) {
                paths += try self.paths(below: path)
            } else {
                paths.append(path)
            }
        }
        if let failure { throw .init(failure) }
        return paths.sorted()
    }

    /// Whether a link leads to a folder, and to none that its path goes through: that would never end.
    private func leadsOn(_ link: String) -> Bool {
        let link = location(of: link)
        guard let target = try? Stamp(link, followsLink: true), target.isFolder else { return false }
        let above = sequence(first: link.deletingLastPathComponent()) { $0.path == "/" ? nil : $0.deletingLastPathComponent() }
        return !above.contains { (try? Stamp($0, followsLink: true))?.isSameItem(as: target) == true }
    }

    private func onDisk<Value>(_ path: String, _ body: () throws -> Value) throws(Problem) -> Value {
        do { return try body() } catch { throw .init(error, about: path) }
    }

    private func inHistory<Value>(_ body: () throws(HistoryProblem) -> Value) throws(Problem) -> Value {
        do throws(HistoryProblem) { return try body() } catch { throw .history(error) }
    }

    // MARK: A place on the same disk

    /// An empty folder outside this one, but on the disk of a folder in it, which may not be there yet. From there, a file takes its place in one
    /// step. A link can lead to another disk.
    private static func makePlace(near folder: URL) throws -> URL {
        var folder = folder
        while !FileManager.default.fileExists(atPath: folder.path), folder.path != "/" { folder.deleteLastPathComponent() }
        return try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder.resolvingSymlinksInPath(), create: true
        )
    }

    private func makePlace(for path: String) throws(Problem) -> URL {
        try onDisk(path) { try Self.makePlace(near: location(of: path).deletingLastPathComponent()) }
    }

    /// Writes a file to the disk before it gets its name. Otherwise, a power cut could leave the name without the content: even after `fsync`,
    /// a disk writes in any order. A disk that doesn't know the better way, such as one in the network, gets `fsync`.
    private static func bringToDisk(_ file: URL) throws {
        // Opening a link would open what it leads to.
        if let there = try Stamp(file), there.isLink || there.isFolder { return }
        let file = try FileHandle(forReadingFrom: file)
        defer { try? file.close() }
        if fcntl(file.fileDescriptor, F_BARRIERFSYNC) != 0 { try file.synchronize() }
    }

    /// Deletes what was taken out of the folder, with everything in it.
    private static func delete(_ place: URL) {
        let items = FileManager.default.enumerator(at: place, includingPropertiesForKeys: nil)
        while let item = items?.nextObject() as? URL { try? unlock(item) }
        try? FileManager.default.removeItem(at: place)
    }

    /// A file that is locked in Finder can't be moved or deleted, and its copy is locked too.
    private static func unlock(_ item: URL) throws {
        var item = item, values = URLResourceValues()
        values.isUserImmutable = false
        try item.setResourceValues(values)
    }

    /// A copy that waits next to its place. `large` is nil when it isn't a large one.
    private struct Copy {
        let file: URL
        let large: LargeFiles?
    }

    private static func copy(
        _ source: URL, near folder: URL, or large: LargeFiles?, over limit: Int64, with copyItem: (URL, URL) throws -> Void
    ) throws -> Copy {
        let source = source.resolvingSymlinksInPath()
        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values.isDirectory == true { throw Problem.failed("“\(source.lastPathComponent)” is a folder.") }
        let large = Int64(values.fileSize ?? 0) > limit ? large : nil
        try large?.makeFolder()
        let place = try makePlace(near: large?.url ?? folder)
        do {
            let copy = place.appending(path: "copy", directoryHint: .notDirectory)
            try copyItem(source, copy)
            try unlock(copy)
            // The person may delete the original now.
            try bringToDisk(copy)
            return Copy(file: copy, large: large)
        } catch {
            try? FileManager.default.removeItem(at: place)
            throw error
        }
    }

    private func take(_ copy: Copy, to path: String) throws(Problem) -> Int64 {
        defer { try? FileManager.default.removeItem(at: copy.file.deletingLastPathComponent()) }
        try check(path)
        let size = (try? Stamp(copy.file))?.size ?? 0
        if let large = copy.large {
            try takeLarge(copy.file, into: large, for: path)
        } else {
            try replace(path, with: copy.file)
            dropLine(of: path)
        }
        return size
    }
}
