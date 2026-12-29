import Foundation
import GitClient
import os

/// The older versions of a folder: a git repository outside it. git gets none of the person's settings.
struct History {
    typealias Problem = VersionedFolder.HistoryProblem

    /// What git has read for the next version.
    struct Staged {
        /// What changed since the newest version.
        var changes: [VersionedFolder.Change]
        /// Whether there is no version yet.
        var isFirst: Bool
        /// The files that git was asked to read, as they were then. Nil: the file is gone.
        var stamps: [String: Stamp?]
        /// Files that are too large, or that can't be read, and folders that are another repository.
        var leftOut: Set<String>
    }

    let repository: URL
    let folder: URL
    let settings: VersionedFolder.Settings
    let tools: Tools
    private var git: any Git.Client
    /// Whether git was checked, and found new enough.
    private var isNewEnough = false
    private var lock: FolderLock?
    /// git puts a larger file into its history as it is, without looking for what is the same in others. In bytes.
    private static let bigFile: Int64 = 1 << 20

    init(repository: URL, folder: URL, settings: VersionedFolder.Settings, tools: Tools) {
        (self.repository, self.folder, self.settings, self.tools) = (repository, folder, settings, tools)
        git = Self.git(for: repository, tools: tools)
    }

    /// git gets nothing else of the environment: a home would bring the person's settings, such as a list of files to ignore. Without `GIT_DIR`,
    /// it looks for a repository, and when this one is damaged, it can find another one in the folders above.
    private static func git(for repository: URL, tools: Tools, adding more: [String: String] = [:]) -> any Git.Client {
        Git.client(settings: .init(timeout: tools.timeout, executable: tools.git, environment: [
            "PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_DIR": repository.path,
        ].merging(more) { $1 }))
    }

    /// Whether there can be an older version, also when git can't read it now, or when its disk isn't there.
    var exists: Bool { do { return try Stamp(repository) != nil } catch { return true } }

    // MARK: Making a version

    /// Has git read what changed in the folder, or only some of its files.
    mutating func stage(only: Set<String>? = nil) throws(Problem) -> Staged {
        try prepare()
        // Both lists come from git, so the names have the bytes that git knows. `--others` also has what a .gitignore leaves out.
        let changed = try changes(["diff-files"]) + list(["ls-files", "-z", "--others"]).map { .init(path: $0, kind: .added) }
        var staged = Staged(changes: [], isFirst: try !hasVersions(), stamps: [:], leftOut: [])
        var gone = Data(), small = Data(), big = Data(), size: Int64 = 0
        for change in changed where only?.contains(change.path) != false {
            let path = change.path, name = Data(path.utf8) + [0]
            // Another repository has a slash at its end.
            if path.hasSuffix("/") { staged.leftOut.insert(String(path.dropLast())); continue }
            let file = folder.appending(path: path, directoryHint: .notDirectory)
            if isOfMacOS(file.lastPathComponent) { continue }
            let there: Stamp?
            do { there = try Stamp(file) } catch { staged.leftOut.insert(path); continue }
            // Where a folder is now, the file is gone.
            let stamp = there?.isFolder == true ? nil : there, isGone = there == nil || change.kind == .removed
            if isGone { gone += name }
            // git takes it for gone, but it is there: behind a link. No version has it then, and it is still whose it was.
            if isGone, stamp != nil { continue }
            staged.stamps[path] = .some(stamp)
            // One file that git can't read would stop the whole version. Of a link, git keeps where it leads.
            if let stamp, stamp.size > settings.largestFile || !stamp.isLink && access(file.path, R_OK) != 0 {
                staged.leftOut.insert(path)
            } else if !isGone {
                let bytes = stamp?.size ?? 0
                if bytes > Self.bigFile { big += name } else { small += name }
                size += bytes
            }
        }
        // What is gone comes first, because something else can have taken its place. The names go in as they are: here, they are no patterns.
        if !gone.isEmpty { _ = try run(["update-index", "-z", "--force-remove", "--stdin"], input: gone) }
        // git 2.54 fails when a big file comes after a small one in the same run. It collects the small ones in a folder, starts to write the big
        // one in there, and then takes that folder away.
        for names in [small, big] where !names.isEmpty {
            // Takes the files as they are, also in the place of a folder that git knows, and forgets one that has gone since.
            let timeout = tools.timeout + Double(size) / 1_000_000
            _ = try run(["update-index", "-z", "--add", "--remove", "--replace", "--stdin"], input: names, timeout: timeout)
        }
        staged.changes = try stagedChanges(isFirst: staged.isFirst)
        return staged
    }

    func commit(_ title: String) throws(Problem) {
        // As input, it can have any length.
        _ = try run(["commit", "--quiet", "--allow-empty-message", "--file=-"], input: Data(title.utf8))
    }

    private func stagedChanges(isFirst: Bool) throws(Problem) -> [VersionedFolder.Change] {
        // Without input, `mktree` gives the empty folder.
        try changes(["diff-index", "--cached", "--no-renames", isFirst ? text(run(["mktree"])) : "HEAD"])
    }

    /// What one of git's commands finds changed.
    private func changes(_ command: [String]) throws(Problem) -> [VersionedFolder.Change] {
        let fields = try list([command[0], "-z", "--name-status"] + command.dropFirst())
        return stride(from: 0, to: fields.count - 1, by: 2).map { index in
            .init(path: fields[index + 1], kind: fields[index] == "A" ? .added : fields[index] == "D" ? .removed : .changed)
        }
    }

    // MARK: Older versions

    /// The newest first. Nil: those of the branch in use.
    mutating func versions(on branch: String?) throws(Problem) -> [VersionedFolder.Version] {
        try prepare()
        return try commits(on: branch, limit: .max).map(VersionedFolder.Version.init)
    }

    mutating func branches() throws(Problem) -> [VersionedFolder.Branch] {
        try prepare()
        let found = try ask { [git, folder] () async throws(Git.Error) in try await git.branches(at: folder) }
        if !found.contains(where: \.isCurrent) { try checkIsEmpty() }
        return found.map { .init(id: $0.id, name: $0.name, isCurrent: $0.isCurrent, latest: .init($0.latest)) }
    }

    /// The files that git has read. After a version was made, those are the files in it.
    func files() throws(Problem) -> Set<String> { Set(try list(["ls-files", "-z"])) }

    // Of another repository that the person has put into a version, git has only the name of a commit. So the next two leave it out, and it stays
    // as it is in the folder.

    func files(in version: String) throws(Problem) -> Set<String> {
        // Each is like "100644 blob 257cc56<tab>Notes/1/note.json", and another repository has the number 160000.
        Set(try list(["ls-tree", "-r", "-z", "--full-tree", version]).filter { !$0.hasPrefix("160000 ") }.compactMap { line in
            line.firstIndex(of: "\t").map { String(line[line.index(after: $0)...]) }
        })
    }

    /// What is different in the files that git has read. Those that are added are not in that version.
    func changes(since version: String) throws(Problem) -> [VersionedFolder.Change] {
        try changes(["diff-index", "--cached", "--no-renames", "--ignore-submodules=all", version])
    }

    /// Writes files of a version into another folder, which isn't there yet.
    func write(_ paths: [String], of version: String, to place: URL) throws(Problem) {
        if paths.isEmpty { return }
        // git needs its own list of files for that. The one in the repository is for the folder.
        var other = self
        other.git = Self.git(for: repository, tools: tools, adding: ["GIT_INDEX_FILE": place.appendingPathExtension("index").path])
        do throws(Problem) {
            _ = try other.run(["read-tree", version])
            _ = try other.run(["checkout-index", "-z", "--stdin", "--prefix=\(place.path)/"], input: Data(paths.flatMap { Array($0.utf8) + [0] }))
        } catch {
            // The person knows the file, and not that place.
            guard case .failed(let words) = error else { throw error }
            throw .failed(words.replacing("\(place.path)/", with: ""))
        }
    }

    /// Has git take the folder for this version. The next one then has the names from there, also those that differ only in capitals.
    func reset(to version: String) throws(Problem) { _ = try run(["read-tree", "--reset", version]) }

    /// Takes all versions away, also when they are damaged. The next one starts a new history.
    mutating func erase() throws(Problem) {
        try takeLock()
        do {
            // First out of the way, so that a crash can't leave half of it.
            let old = repository.appendingPathExtension("old")
            if FileManager.default.fileExists(atPath: old.path) { try FileManager.default.removeItem(at: old) }
            guard exists else { return }
            try FileManager.default.moveItem(at: repository, to: old)
            try FileManager.default.removeItem(at: old)
        } catch { throw .failed(error.localizedDescription) }
    }

    private func hasVersions() throws(Problem) -> Bool {
        try !commits(on: nil, limit: 1).isEmpty
    }

    private func commits(on branch: String?, limit: Int) throws(Problem) -> [Git.Commit] {
        let found = try ask { [git, folder] () async throws(Git.Error) in try await git.commits(on: branch, limit: limit, at: folder) }
        if branch == nil, found.isEmpty { try checkIsEmpty() }
        return found
    }

    /// git finds no commits on the branch in use. When the branch was lost, that is all it says, and the next version would start anew. But then
    /// there still is a log of it.
    private func checkIsEmpty() throws(Problem) {
        guard let branch = try? text(run(["symbolic-ref", "--quiet", "HEAD"])), (try? run(["reflog", "exists", branch])) != nil else { return }
        throw .failed("The history is damaged.")
    }

    // MARK: The repository

    /// Checks git, and makes the repository when it isn't there.
    private mutating func prepare() throws(Problem) {
        if !isNewEnough { try checkAge() }
        do {
            let files = FileManager.default
            try? files.removeItem(at: repository.appendingPathExtension("old"))
            if try Stamp(repository) == nil {
                // Under another name first, so that a crash leaves no half of a repository.
                let new = repository.appendingPathExtension("new")
                try? files.removeItem(at: new)
                try files.createDirectory(at: new, withIntermediateDirectories: true)
                _ = try start(["init", "--quiet", "--bare", "--initial-branch=main", "--template=", new.path])
                // It has a folder, for the person's own git: see `point`.
                _ = try start(["--git-dir=\(new.path)", "config", "core.bare", "false"])
                try files.createDirectory(at: new.appending(path: "info"), withIntermediateDirectories: true)
                // Every file keeps its bytes, whatever a .gitattributes in the folder says.
                try Data("* -text -ident -filter -working-tree-encoding\n".utf8).write(to: new.appending(path: "info/attributes"))
                try files.moveItem(at: new, to: repository)
            }
        } catch { throw error as? Problem ?? .failed(error.localizedDescription) }
        try takeLock()
        point()
    }

    /// Two copies of a folder have the same history. Only one program uses it at a time, so an old lock of git in it is nobody's.
    private mutating func takeLock() throws(Problem) {
        if lock?.isStill(at: repository) == true { return }
        lock = nil
        do throws(VersionedFolder.Problem) { lock = try FolderLock(repository) } catch {
            // Anything else is a problem for git too, and git says more about it.
            if error == .inUse { throw .inUse }
        }
    }

    private mutating func checkAge() throws(Problem) {
        let words = text(try start(["version"]))
        if let match = words.firstMatch(of: /(\d+)\.(\d+)[.\d]*/), let major = Int(match.1), let minor = Int(match.2) {
            // GIT_CONFIG_GLOBAL is new in 2.32. No older git was tried.
            if (major, minor) < (2, 32) { throw .gitTooOld(String(match.0)) }
        }
        isNewEnough = true
    }

    /// Lets the person use git in the folder too, with a line that says where the repository is. Never in a folder that is part of another
    /// repository, because that one would then leave it out, and never in place of a `.git` of the person.
    private func point() {
        let pointer = folder.appending(path: ".git", directoryHint: .notDirectory)
        let line = "gitdir: \(repository.path)\n"
        if let there = try? String(contentsOf: pointer, encoding: .utf8) {
            // One of ours that came from another Mac has the path from there.
            guard there != line, there.hasPrefix("gitdir: "), there.hasSuffix("/\(repository.lastPathComponent)\n") else { return }
        } else {
            var parent = folder.standardizedFileURL
            while true {
                if (try? Stamp(parent.appending(path: ".git", directoryHint: .notDirectory))) != nil { return }
                if parent.path == "/" { break }
                parent.deleteLastPathComponent()
            }
        }
        try? Data(line.utf8).write(to: pointer, options: .atomic)
    }

    // MARK: Running git

    private func list(_ arguments: [String]) throws(Problem) -> [String] {
        try run(arguments).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    private func text(_ output: Data) -> String { String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines) }

    /// Runs git on the folder, with all that the history needs.
    private func run(_ arguments: [String], input: Data = Data(), timeout: TimeInterval? = nil) throws(Problem) -> Data {
        // init asks the disk of the history. The folder can be on another one.
        let disk = try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey, .volumeSupportsAccessPermissionsKey])
        let options = [
            "user.name=\(settings.author)", "user.email=nobody@localhost", "core.hooksPath=/dev/null",
            "core.ignorecase=\(disk?.volumeSupportsCaseSensitiveNames != true)",
            // On a disk without rights, every file looks like a program, and so every file would have changed.
            "core.fileMode=\(disk?.volumeSupportsAccessPermissions == true)",
            // A file isn't read again when only its tags in Finder changed.
            "core.trustctime=false",
            // A power cut doesn't break the history.
            "core.fsync=all", "core.fsyncMethod=batch",
            // Otherwise it is 512 MB, and git's cleanup takes a gigabyte of memory for a few videos.
            "core.bigFileThreshold=\(Self.bigFile)",
            // Nothing goes on in the background after a call.
            "gc.autoDetach=false",
        ]
        return try start(["--work-tree=\(folder.path)"] + options.flatMap { ["-c", $0] } + arguments, input: input, timeout: timeout)
    }

    private func start(_ arguments: [String], input: Data = Data(), timeout: TimeInterval? = nil) throws(Problem) -> Data {
        try ask { [git, folder] () async throws(Git.Error) in try await git.run(arguments, input: input, timeout: timeout, at: folder) }
    }

    private func ask<Answer: Sendable>(_ question: @escaping @Sendable () async throws(Git.Error) -> Answer) throws(Problem) -> Answer {
        do throws(Git.Error) {
            do throws(Git.Error) { return try waitForGit(question) } catch {
                guard removeOldLock(error.message) else { throw error }
                return try waitForGit(question)
            }
        } catch {
            switch error {
            case .gitMissing: throw .gitMissing
            // `prepare` has seen that it is there.
            case .notARepository: throw .failed("The history is damaged.")
            default: throw .failed(error.message)
            }
        }
    }

    /// A crash leaves git's lock behind, and then nothing works anymore.
    private func removeOldLock(_ errors: String) -> Bool {
        guard let match = errors.firstMatch(of: /Unable to create '(.+\.lock)': File exists/) else { return false }
        let lock = URL(filePath: String(match.1))
        guard let made = try? FileManager.default.attributesOfItem(atPath: lock.path)[.modificationDate] as? Date,
            -made.timeIntervalSinceNow > tools.oldestLock
        else { return false }
        return (try? FileManager.default.removeItem(at: lock)) != nil
    }
}

/// Holds this thread until git has answered, so that nothing else happens to the folder meanwhile. Only the queue of a folder may call it: its
/// thread is none of Swift's own, which have to go on to run git.
private func waitForGit<Answer: Sendable>(_ question: @escaping @Sendable () async throws(Git.Error) -> Answer) throws(Git.Error) -> Answer {
    let answered = DispatchSemaphore(value: 0)
    let answer = OSAllocatedUnfairLock<Result<Answer, Git.Error>?>(initialState: nil)
    Task.detached(priority: .userInitiated) {
        let result: Result<Answer, Git.Error>
        do throws(Git.Error) { result = .success(try await question()) } catch { result = .failure(error) }
        answer.withLock { $0 = result }
        answered.signal()
    }
    answered.wait()
    return try answer.withLock { $0! }.get()
}

extension VersionedFolder.Version {
    fileprivate init(_ commit: Git.Commit) { self.init(id: commit.id, date: commit.committed, title: commit.title) }
}
