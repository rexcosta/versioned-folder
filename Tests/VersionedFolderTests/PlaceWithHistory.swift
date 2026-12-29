import Foundation
import Testing
import os

@testable import VersionedFolder

extension Place {
    /// A git that does something of its own first. It goes on as the real one, unless the lines end it.
    func standIn(_ lines: String) throws -> URL {
        let script = root.appending(path: "git-\(UUID().uuidString)")
        try Data("#!/bin/sh\n\(lines)\nexec /usr/bin/git \"$@\"\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    /// What the person does with git in the folder.
    @discardableResult
    func gitInTheFolder(_ arguments: String...) throws -> String {
        try shell("/usr/bin/git", ["-C", folder.path] + arguments, ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"])
    }

    /// Another folder, without older versions.
    func openAnother() async throws -> VersionedFolder {
        try await VersionedFolder.create(root.appending(path: "Another"), settings: plain)
    }

    /// With a time that only the test moves on, and the quiet time of the package.
    func open(_ clock: TestClock, git: URL? = nil) async throws -> VersionedFolder {
        var tools = clock.tools
        tools.git = git
        return try await open(tools) { $0.quiet = VersionedFolder.Settings(history: nil, author: "", title: $0.title).quiet }
    }

    static let partsOfAHistory = ["HEAD", "index", "config", "objects", "refs/heads/main"]

    func damage(_ part: String) throws {
        let item = history.appending(path: part)
        try FileManager.default.removeItem(at: item)
        if part == "objects" { return try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true) }
        try Data("[x".utf8).write(to: item)
    }

    /// Runs the git of this Mac on the history, with none of the package's code.
    @discardableResult
    func git(_ arguments: String...) throws -> String {
        try shell("/usr/bin/git", ["--git-dir=\(history.path)"] + arguments, ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"])
    }

    /// The text of a file in the newest version.
    func kept(_ path: String) throws -> String { try git("show", "HEAD:\(path)") }
}

extension VersionedFolder {
    /// The newest first.
    var titles: [String] { get throws(Problem) { try versions().map(\.title) } }
}

/// A clock that the test moves on.
final class TestClock: Sendable {
    private struct State {
        var now = ContinuousClock.now
        var sleepers: [(end: ContinuousClock.Instant, wake: CheckedContinuation<Void, Never>)] = []
    }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    deinit { state.withLockUnchecked { $0.sleepers.forEach { $0.wake.resume() } } }

    var tools: Tools { Tools(now: { self.state.withLockUnchecked { $0.now } }, sleep: { await self.sleep(until: $0) }) }

    /// Whether something waits for a later time.
    var isWaitedFor: Bool { state.withLockUnchecked { !$0.sleepers.isEmpty } }

    func move(by duration: Duration) {
        state.withLockUnchecked { state in
            state.now += duration
            let end = state.sleepers.partition { $0.end <= state.now }
            state.sleepers[end...].forEach { $0.wake.resume() }
            state.sleepers.removeSubrange(end...)
        }
    }

    private func sleep(until end: ContinuousClock.Instant) async {
        await withCheckedContinuation { wake in
            state.withLockUnchecked { state in
                if end <= state.now { wake.resume() } else { state.sleepers.append((end, wake)) }
            }
        }
    }
}
