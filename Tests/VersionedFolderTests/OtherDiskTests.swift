import Foundation
import Testing

@testable import VersionedFolder

@Suite struct OtherDiskTests {
    @Test func namesThatDifferOnlyByCaseAreTwoFiles() async throws {
        let disk = try Disk("Case-sensitive APFS"), place = try Place(on: disk.url), folder = try await place.open()
        for (text, name) in [("1", "Log.txt"), ("2", "log.txt")] {
            try await folder.write(text, to: name)
            await folder.makeVersion()
        }
        #expect(try await folder.titles == ["saved: +log.txt", "first: +Log.txt"])
        try await folder.remove("Log.txt")
        try await folder.goBack(to: folder.version(0))
        #expect(place.text("Log.txt") == "1" && place.text("log.txt") == "2")
        await folder.close()
    }

    @Test func aDiskThatIsPulledOutLosesNothing() async throws {
        let disk = try Disk("ExFAT"), place = try Place(on: disk.url), folder = try await place.open()
        try await folder.write("1", to: "Notes/1/note.json")
        try await folder.copy(URL(filePath: "/etc/hosts"), to: "Notes/1/hosts")
        await folder.makeVersion()
        try disk.pull()
        await #expect(throws: VersionedFolder.Problem.notFound) { try await folder.write("2", to: "Notes/1/note.json") }
        await #expect(throws: VersionedFolder.Problem.notFound) { try await folder.files() }
        await folder.close()
        await #expect(throws: VersionedFolder.Problem.notFound) { try await VersionedFolder.open(place.folder, settings: place.settings) }
        try disk.plugIn()
        let next = try await VersionedFolder.open(place.folder, settings: place.settings)
        #expect(try await next.text("Notes/1/note.json") == "1")
        await next.makeVersion()
        #expect(try await next.titles == ["first: +Notes/1/hosts +Notes/1/note.json"])
        try await next.remove("Notes/1/hosts")
        try await next.write("2", to: "Notes/1/note.json")
        try await next.goBack(to: next.version(0))
        #expect(try await next.files() == ["Notes/1/hosts", "Notes/1/note.json"])
        #expect(try await next.text("Notes/1/note.json") == "1")
        #expect(try place.inTrash == [] && disk.temporaryItems == [])
        await next.close()
    }

    /// The person has moved the notes there, and left a link.
    @Test func aFolderBehindALinkCanBeOnAnotherDisk() async throws {
        let disk = try Disk("APFS"), place = try Place(), folder = try await place.open(), note = "Notes/1/note.json"
        try FileManager.default.createDirectory(at: disk.url.appending(path: "Notes"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: place.folder.appending(path: "Notes"), withDestinationURL: disk.url.appending(path: "Notes"))
        for text in ["1", "2"] { try await folder.write(text, to: note) }
        try await folder.copy(URL(filePath: "/etc/hosts"), to: "Notes/1/hosts")
        await folder.makeVersion()
        #expect(try await folder.titles == ["first: +Notes"])
        #expect(try await folder.files() == ["Notes/1/hosts", note])
        #expect(try await folder.text(note) == "2")
        try await folder.remove("Notes/1")
        #expect(try place.inTrash == ["1", "1/hosts", "1/note.json"])
        #expect(try disk.temporaryItems == [])
        await folder.close()
    }
}
