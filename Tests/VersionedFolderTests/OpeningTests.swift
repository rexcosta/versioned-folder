import Foundation
import Testing

@testable import VersionedFolder

@Suite struct OpeningTests {
    @Test func openingNeverMakesAFolder() async throws {
        let place = try Place()
        await #expect(throws: VersionedFolder.Problem.notFound) { try await VersionedFolder.open(place.folder, settings: place.plain) }
        #expect(!place.has(""))
        let folder = try await VersionedFolder.create(place.folder, settings: place.plain)
        try await folder.write("x", to: "a")
        await folder.close()
        #expect(try await VersionedFolder.create(place.folder, settings: place.plain).text("a") == "x")
    }

    @Test func aFileInPlaceOfTheFolderIsNoFolder() async throws {
        let place = try Place()
        try Data().write(to: place.root.appending(path: "Data"))
        await #expect(throws: VersionedFolder.Problem.notFound) { try await VersionedFolder.open(place.folder, settings: place.plain) }
    }

    @Test func aLinkToTheFolderIsTheFolder() async throws {
        let place = try Place(), real = place.root.appending(path: "Real", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: real.appending(path: "a"))
        try FileManager.default.createSymbolicLink(at: place.folder, withDestinationURL: real)
        let folder = try await place.openPlain()
        #expect(try await folder.files() == ["a"])
        #expect(folder.url.path == real.path)
        await #expect(throws: VersionedFolder.Problem.inUse) { try await VersionedFolder.open(real, settings: place.plain) }
        // The disk that it points to isn't there.
        await folder.close()
        try FileManager.default.removeItem(at: real)
        await #expect(throws: VersionedFolder.Problem.notFound) { try await VersionedFolder.open(place.folder, settings: place.plain) }
    }

    @Test func onlyOneHasTheFolderOpen() async throws {
        let place = try Place(), folder = try await place.openPlain()
        await #expect(throws: VersionedFolder.Problem.inUse) { try await VersionedFolder.open(place.folder, settings: place.plain) }
        await folder.close()
        // A program that is just being started has a copy of all that is open, for a moment. It must not keep the lock.
        let starting = (1...4).map { _ in Task.detached { while !Task.isCancelled { try shell("/usr/bin/true", []) } } }
        for _ in 1...100 { try await place.openPlain().close() }
        for task in starting { task.cancel() }
    }

    @Test func aFolderWithoutAccessIsAProblemOfItsOwn() async throws {
        let place = try Place()
        try place.put("x", in: "Notes/a")
        // A folder in it that can't be read is no empty folder either.
        let words = "The file “Notes” couldn’t be opened because you don’t have permission to view it."
        for (path, problem) in [("", VersionedFolder.Problem.noAccess), ("Notes", .failed(words))] {
            let folder = place.folder.appending(path: path)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            await #expect(throws: problem) { try await VersionedFolder.open(place.folder, settings: place.plain) }
        }
    }

    @Test func aClosedFolderIsClosed() async throws {
        let place = try Place(), folder = try await place.openPlain(), closed = VersionedFolder.Problem.closed
        await folder.close()
        await folder.close()
        await #expect(throws: closed) { try await folder.write("x", to: "a") }
        await #expect(throws: closed) { try await folder.read("a") }
        await #expect(throws: closed) { try await folder.files() }
        await #expect(throws: closed) { try await folder.remove("a") }
        await #expect(throws: closed) { try await folder.copy(URL(filePath: "/etc/hosts"), to: "a") }
    }

    @Test func aFolderThatWasMovedIsNotMadeAgain() async throws {
        let place = try Place(), folder = try await place.openPlain(), gone = VersionedFolder.Problem.notFound
        try await folder.write("x", to: "a")
        let elsewhere = place.root.appending(path: "Elsewhere")
        try FileManager.default.moveItem(at: place.folder, to: elsewhere)
        await #expect(throws: gone) { try await folder.write("y", to: "a") }
        #expect(!place.has(""))
        // Another folder in its place isn't the same one.
        try FileManager.default.createDirectory(at: place.folder, withIntermediateDirectories: true)
        await #expect(throws: gone) { try await folder.read("a") }
        try FileManager.default.removeItem(at: place.folder)
        try FileManager.default.moveItem(at: elsewhere, to: place.folder)
        #expect(try await folder.text("a") == "x")
    }
}
