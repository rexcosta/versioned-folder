import Foundation
import Testing

@testable import VersionedFolder

/// With a history: nothing is replaced or removed before a version has it. What no version can have goes to the Trash.
@Suite struct KeepingTests {
    @Test func theFirstChangeWaitsForAVersionOfWhatWasThere() async throws {
        let place = try Place(), first = try await place.open()
        try await first.write("1", to: "a")
        await first.close()
        for path in ["a", "b"] { try place.put("by hand", in: path) }
        let folder = try await place.open()
        try await folder.write("2", to: "a")
        #expect(try await folder.titles == ["found: +b ~a", "first: +a"])
        #expect(try place.kept("a") == "by hand")
        #expect(place.text("a") == "2")
    }

    @Test(arguments: [false, true]) func theChangeOfSomeoneElseIsKeptBeforeItIsReplaced(isRead: Bool) async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try place.put("by hand", in: "a")
        if isRead { #expect(try await folder.text("a") == "by hand") }
        for text in ["2", "3"] { try await folder.write(text, to: "a") }
        // Only one version, although it was replaced twice.
        #expect(try await folder.titles == ["found: ~a", "first: +a"])
        #expect(try place.kept("a") == "by hand")
        #expect(try place.inTrash == [])
    }

    @Test func theChangeOfSomeoneElseIsKeptBeforeItIsRemoved() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "Notes/1/note.json")
        await folder.makeVersion()
        try place.put("by hand", in: "Notes/1/attachments/new.txt")
        try await folder.remove("Notes/1")
        #expect(!place.has("Notes/1"))
        #expect(try place.kept("Notes/1/attachments/new.txt") == "by hand")
        #expect(try place.inTrash == [])
    }

    @Test func severalRemovalsHaveOneVersionBeforeAndOneAfter() async throws {
        let place = try Place(), folder = try await place.open()
        for number in 1...3 { try await folder.write("1", to: "Notes/\(number)/note.json") }
        await folder.makeVersion()
        try await folder.write("2", to: "Notes/2/note.json")
        try await folder.write("2", to: "reminders.json")
        for number in 1...3 { try await folder.remove("Notes/\(number)") }
        // The reminders aren't in it: they can be half of the same change.
        #expect(try await folder.titles == ["saved: ~Notes/2/note.json", "first: +Notes/1/note.json +Notes/2/note.json +Notes/3/note.json"])
        await folder.makeVersion()
        #expect(try await folder.titles.first == "saved: +reminders.json -Notes/1/note.json -Notes/2/note.json -Notes/3/note.json")
        #expect(try await folder.versions().count == 3)
        #expect(try place.inTrash == [])
    }

    @Test func aNoteWithALargeFileGoesToTheTrashAsOne() async throws {
        let place = try Place(), folder = try await place.open { $0.largestFile = 10 }
        try await folder.write("1", to: "1/note.json")
        try await folder.write("12345678901", to: "1/attachments/video.mov")
        try await folder.write("1", to: "2/note.json")
        for note in ["1", "2"] { try await folder.remove(note) }
        #expect(try place.inTrash == ["1", "1/attachments", "1/attachments/video.mov", "1/note.json"])
        // A version has it, but not as large as it is now.
        try await folder.write("small", to: "grew")
        await folder.makeVersion()
        try await folder.write("12345678901", to: "grew")
        try await folder.remove("grew")
        #expect(try place.inTrash.contains("grew"))
    }

    /// No version has it, and the program doesn't know it.
    @Test func aLargeFileOfSomeoneElseGoesToTheTrashBeforeItIsReplaced() async throws {
        let place = try Place(), folder = try await place.open { $0.largestFile = 10 }
        try await folder.write("small", to: "a")
        for path in ["a", "b"] { try place.put("large, by hand", in: path) }
        for _ in 1...2 { await folder.makeVersion() }
        for path in ["a", "b"] { for text in ["1", "2"] { try await folder.write(text, to: path) } }
        #expect(try place.inTrash == ["a", "b"])
        #expect(try String(contentsOf: place.trash.appending(path: "a"), encoding: .utf8) == "large, by hand")
        // A large one of the program itself doesn't: it would fill the Trash each time that it is saved.
        for number in 1...3 {
            try await folder.write("large, number \(number)", to: "own")
            for _ in 1...2 { await folder.makeVersion() }
        }
        #expect(try place.inTrash == ["a", "b"])
    }

    /// After a new start, nobody knows whose it is.
    @Test func aLargeFileThatWasThereAtTheStartGoesToTheTrashToo() async throws {
        let place = try Place()
        try place.put("large, by hand", in: "a")
        let folder = try await place.open { $0.largestFile = 10 }
        for text in ["1", "2"] { try await folder.write(text, to: "a") }
        #expect(try place.inTrash == ["a"])
        #expect(try String(contentsOf: place.trash.appending(path: "a"), encoding: .utf8) == "large, by hand")
    }

    /// git keeps where a link leads, and not what is there.
    @Test func aFileBehindALinkGoesToTheTrashToo() async throws {
        let place = try Place(), elsewhere = place.root.appending(path: "Elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let first = try await place.open()
        try FileManager.default.createSymbolicLink(at: place.folder.appending(path: "Notes"), withDestinationURL: elsewhere)
        for text in ["1", "2"] { try await first.write(text, to: "Notes/a") }
        #expect(try place.inTrash == [])
        await first.close()
        try place.put("by hand", in: "Notes/a")
        let folder = try await place.open()
        for text in ["3", "4"] { try await folder.write(text, to: "Notes/a") }
        #expect(try place.inTrash == ["a"])
        #expect(try String(contentsOf: place.trash.appending(path: "a"), encoding: .utf8) == "by hand")
        #expect(place.text("Notes/a") == "4")
    }

    /// The person has moved the folder, left a link, and changed something there. git only sees that the files are gone.
    @Test func aChangeBehindANewLinkGoesToTheTrash() async throws {
        let place = try Place(), folder = try await place.open(), elsewhere = place.root.appending(path: "Elsewhere")
        try await folder.write("1", to: "Notes/a")
        await folder.makeVersion()
        try FileManager.default.moveItem(at: place.folder.appending(path: "Notes"), to: elsewhere)
        try FileManager.default.createSymbolicLink(at: place.folder.appending(path: "Notes"), withDestinationURL: elsewhere)
        try place.put("by hand", in: "Notes/a")
        await folder.makeVersion()
        try await folder.write("2", to: "Notes/a")
        #expect(try place.inTrash == ["a"])
        #expect(place.text("Notes/a") == "2")
    }

    /// Someone can have changed it while the program was closed. Only a version could tell, and there can be none now.
    @Test func whatWasThereAtTheStartGoesToTheTrashWhenTheHistoryFails() async throws {
        let place = try Place(), first = try await place.open()
        try await first.write("1", to: "a")
        await first.close()
        try place.put("by hand", in: "a")
        try place.damage("HEAD")
        let folder = try await place.open()
        for text in ["2", "3"] { try await folder.write(text, to: "a") }
        #expect(try place.inTrash == ["a"])
        #expect(try String(contentsOf: place.trash.appending(path: "a"), encoding: .utf8) == "by hand")
        #expect(try await folder.files() == ["a"])
        #expect(place.text("a") == "3")
        // Without git, there never was a history. The Trash would fill with each file that a program saves.
        let other = try Place()
        try other.put("1", in: "a")
        try await other.open(Tools(git: other.root.appending(path: "no git"))).write("2", to: "a")
        #expect(try other.inTrash == [])
    }

    /// git leaves these out without an error: a repository in the folder, also one without other files, and a name that could be `.git` on
    /// Windows.
    @Test(arguments: ["project/readme", "project/.git/description", "git~1"]) func whatGitDoesNotTakeGoesToTheTrash(_ path: String) async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "1/note.json")
        try place.put("x", in: "1/\(path)")
        if path.contains("/") { try shell("/usr/bin/git", ["init", "-q", place.folder.appending(path: "1/project").path]) }
        try await folder.remove("1")
        #expect(await folder.historyProblem == nil)
        #expect(try place.inTrash.contains("1/\(path)"))
        #expect(!place.has("1"))
    }

    @Test func whenGitFailsItGoesToTheTrash() async throws {
        let place = try Place(), fails = place.root.appending(path: "fails")
        let git = try place.standIn("case \"$*\" in *commit*) if [ -e '\(fails.path)' ]; then exit 128; fi;; esac")
        let folder = try await place.open(Tools(git: git))
        for path in ["a", "b"] { try await folder.write("1", to: path) }
        await folder.makeVersion()
        try Data().write(to: fails)
        try place.put("by hand", in: "a")
        // git has read it by now, but it is in no version.
        await folder.makeVersion()
        try await folder.write("2", to: "a")
        try await folder.write("2", to: "b")
        try await folder.remove("b")
        #expect(try place.inTrash == ["a", "b"])
        #expect(try String(contentsOf: place.trash.appending(path: "a"), encoding: .utf8) == "by hand")
        #expect(place.text("a") == "2")
    }

    /// Deleting it in its place would stop in the middle.
    @Test func aNoteWithALockedFileIsRemovedAsOne() async throws {
        let disk = try Disk("APFS"), place = try Place(on: disk.url), folder = try await place.open()
        for path in ["Notes/1/a", "Notes/1/b", "Notes/1/c"] { try await folder.write("1", to: path) }
        try place.folder.appending(path: "Notes/1/b").lock(true)
        // What a link points to is none of the folder's business.
        let elsewhere = place.root.appending(path: "elsewhere")
        try Data().write(to: elsewhere)
        try elsewhere.lock(true)
        defer { try? elsewhere.lock(false) }
        try FileManager.default.createSymbolicLink(at: place.folder.appending(path: "Notes/1/link"), withDestinationURL: elsewhere)
        try await folder.remove("Notes/1")
        #expect(try await folder.files() == [])
        #expect(!place.has("Notes/1"))
        #expect(try disk.temporaryItems == [])
        #expect(try place.inTrash == [])
        #expect(try elsewhere.resourceValues(forKeys: [.isUserImmutableKey]).isUserImmutable == true)
        await folder.close()
    }
}
