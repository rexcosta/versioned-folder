import Foundation
import Testing

@testable import VersionedFolder

@Suite struct CrashTests {
    /// A second process that writes without a pause, with a version every few milliseconds, and is killed.
    @Test(arguments: 1...6) func aCrashLeavesAWholeFileAndAHistoryThatWorks(_ run: Int) async throws {
        let place = try Place(), output = Pipe(), process = try busyWriter(in: place, output: output)
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        // It says so when it is at work, with the number of a program that it started, and that lives on.
        let child = try #require(pid_t(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)))
        defer { kill(child, SIGKILL) }
        await #expect(throws: VersionedFolder.Problem.inUse) { try await place.open() }
        try await Task.sleep(for: .milliseconds(Int.random(in: 0...150)))
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()

        let folder = try await place.open(Tools(oldestLock: 0.5))
        for name in ["numbers.txt", "copies.txt"] {
            let lines = try #require(try await folder.text(name)).split(separator: "\n")
            #expect(lines.count == 20_000 && Set(lines).count == 1)
        }
        let lines = try #require(try await folder.text("numbers.txt")).split(separator: "\n")
        #expect(try await folder.files() == ["copies.txt", "numbers.txt"])
        // git can still be at work for a moment.
        #expect(try await eventually { await folder.makeVersion(); return await folder.historyProblem == nil })
        #expect(try place.kept("numbers.txt") == lines.joined(separator: "\n") + "\n")
        try place.git("fsck", "--strict")
        // Each large file that is there has a line, or goes away now.
        try await folder.deleteOlderVersions()
        #expect(try place.inLarge.count <= 1)
    }

    /// The same in the middle of going back. Some files are the older ones then, and some are the newer ones, but each is there and whole.
    @Test(arguments: 1...4) func aCrashWhileGoingBackLeavesWholeFiles(_ run: Int) async throws {
        let place = try Place(), process = try busyWriter(in: place, "goes back"), paths = (1...40).map { "\($0)" }.sorted()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        #expect(try await eventually { place.text("40")?.first == "2" })
        #expect(try await eventually(every: .milliseconds(1)) { place.text(paths[run * 8 - 1])?.first == "1" })
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
        let texts = paths.map { place.text($0) ?? "" }
        #expect(texts.allSatisfy { $0 == String(repeating: "1", count: 5_000) || $0 == String(repeating: "2", count: 5_000) })

        let folder = try await place.open(Tools(oldestLock: 0.5))
        #expect(try await folder.files() == paths)
        #expect(try await eventually { await folder.makeVersion(); return await folder.historyProblem == nil })
        try place.git("fsck", "--strict")
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(paths.allSatisfy { place.text($0)?.first == "1" })
        #expect(try place.inTrash == [])
    }

    private func busyWriter(in place: Place, _ mode: String = "writes", output: Pipe = Pipe()) throws -> Process {
        let process = Process()
        process.executableURL = Bundle(for: Place.self).bundleURL.deletingLastPathComponent().appending(path: "busy-writer")
        process.arguments = [place.folder, place.history, place.large, place.root.appending(path: "source")].map(\.path) + [mode]
        process.standardOutput = output
        try process.run()
        return process
    }
}
