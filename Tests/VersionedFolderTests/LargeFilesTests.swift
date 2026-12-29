import Foundation
import Testing
import os

@testable import VersionedFolder

/// Files that a program calls large: they have a folder of their own, and a line of text takes their place.
@Suite struct LargeFilesTests {
    private let video = "Notes/1/attachments/video.mov", line = "Notes/1/attachments/video.mov (large file).txt"

    @Test func aLargeFileHasAFolderOfItsOwn() async throws {
        let place = try Place(), folder = try await place.open(), picture = "Notes/1/attachments/a.png"
        #expect(try await folder.copy(place.file("eleven char"), to: video, largeOver: 10) == 11)
        #expect(try await folder.copy(place.file("ten chars."), to: picture, largeOver: 10) == 10)
        // A program sees no difference.
        #expect(try await folder.files() == [picture, video])
        #expect(try await folder.files(in: "Notes/1") == [picture, video])
        #expect(try await folder.text(video) == "eleven char")
        #expect(try await folder.url(of: picture)?.path == place.folder.appending(path: picture).path)
        let url = try #require(try await folder.url(of: video))
        #expect(url.deletingLastPathComponent().path == place.large.path)
        #expect(url.lastPathComponent.wholeMatch(of: /video [0-9][A-F][0-9A-F]{4}\.mov/) != nil)
        #expect(try await folder.url(of: "Notes/1/attachments/b.png") == nil)
        // A person finds the name that it has there.
        #expect(place.text(line) == "\(url.lastPathComponent)\n" && !place.has(video))
        await folder.makeVersion()
        #expect(try await folder.titles == ["first: +\(picture) +\(video)"])
        #expect(try place.kept(line) == "\(url.lastPathComponent)\n")
    }

    /// The program doesn't have to know what is too large for git.
    @Test func whatIsTooLargeForAVersionIsLargeByItself() async throws {
        let place = try Place(), folder = try await place.open { $0.largestFile = 10 }
        for text in ["eleven char", "ten chars."] { try await folder.copy(place.file(text), to: text) }
        try await folder.copy(place.file("eleven char"), to: "again", largeOver: 100)
        #expect(try place.inLarge == ["again ~", "eleven char ~"])
        #expect(try await folder.files() == ["again", "eleven char", "ten chars."])
    }

    @Test func goingBackFindsItAgain() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "Notes/1/note.json")
        try await folder.copy(place.file("video"), to: video, largeOver: 0)
        try await folder.remove("Notes/1")
        #expect(try await folder.files() == [])
        #expect(try place.inLarge == ["video ~.mov"])
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(try await folder.files() == [video, "Notes/1/note.json"])
        #expect(try await folder.text(video) == "video")
        // And forward again.
        try await folder.goBack(to: folder.version(1))
        #expect(try await folder.files() == [])
        #expect(try place.inTrash == [])
    }

    /// Without a history, nobody can go back. The note can be put back from the Trash as one.
    @Test(arguments: [true, false]) func withoutAHistoryItGoesToTheTrashWithItsNote(_ gitIsMissing: Bool) async throws {
        let place = try Place(), folder = gitIsMissing ? try await place.open(Tools(git: place.root.appending(path: "no git"))) : try await place.openPlain()
        try await folder.write("1", to: "Notes/1/note.json")
        try await folder.copy(place.file("video"), to: video, largeOver: 0)
        try await folder.copy(place.file("alone"), to: "alone.mov", largeOver: 0)
        for path in ["Notes/1", "alone.mov"] { try await folder.remove(path) }
        #expect(try place.inTrash == ["1", "1/attachments", "1/attachments/video.mov", "1/note.json", "alone.mov"])
        #expect(try String(contentsOf: place.trash.appending(path: "1/attachments/video.mov"), encoding: .utf8) == "video")
        #expect(try place.inLarge == [])
        #expect(try await folder.files() == [])
    }

    /// git was there before. So an older version can have the file, and nobody can ask.
    @Test func aHistoryThatCanNotBeReadKeepsIt() async throws {
        let place = try Place(), first = try await place.open()
        try await first.copy(place.file("video"), to: video, largeOver: 0)
        await first.close()
        let folder = try await place.open(Tools(git: place.root.appending(path: "no git")))
        try await folder.remove("Notes/1")
        #expect(try place.inLarge == ["video ~.mov"])
        #expect(try place.inTrash.last == "1/attachments/video.mov (large file).txt")
        await folder.close()
        let again = try await place.open()
        try await again.goBack(to: #require(try await again.versions().last))
        #expect(try await again.text(video) == "video")
    }

    @Test func withoutAHistoryWhatIsReplacedGoesToTheTrash() async throws {
        let place = try Place(), folder = try await place.openPlain()
        for text in ["one", "two"] { try await folder.copy(place.file(text), to: "a", largeOver: 0) }
        #expect(try place.inLarge == ["a ~"])
        #expect(try place.inTrash.count == 1)
        try await folder.write("small", to: "a")
        #expect(try place.inLarge == [])
        #expect(try await folder.text("a") == "small")
        #expect(try await folder.files() == ["a"] && !place.has("a (large file).txt"))
    }

    // MARK: Making space

    @Test func whatNobodyNeedsGoesToTheTrashWithTheOlderVersions() async throws {
        let place = try Place(), folder = try await place.open()
        for name in ["kept", "gone"] { try await folder.copy(place.file(name), to: "\(name).mov", largeOver: 0) }
        // Files of the person aren't ours.
        let theirs = ["Invoice 202612.pdf", "holiday.mov", "kept.mov"]
        for name in theirs { try Data().write(to: place.large.appending(path: name)) }
        try await folder.remove("gone.mov")
        #expect(try place.inLarge == (theirs + ["gone ~.mov", "kept ~.mov"]).sorted())
        try await folder.deleteOlderVersions()
        #expect(try place.inLarge == (theirs + ["kept ~.mov"]).sorted())
        #expect(try place.inTrash.count == 1)
        #expect(try await folder.text("kept.mov") == "kept")
        #expect(try await folder.titles == ["first: +kept.mov"])
    }

    /// After a version was made, there is a `.git` too. Which folder macOS lists after it depends on the names.
    @Test(arguments: ["Attachments", "Notes", "Reminders"]) func whatIsInUseStaysInAnyFolder(_ name: String) async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.copy(place.file("video"), to: "\(name)/video.mov", largeOver: 0)
        await folder.makeVersion()
        try await folder.deleteOlderVersions()
        #expect(try place.inTrash == [])
        #expect(try await folder.text("\(name)/video.mov") == "video")
    }

    /// The person has moved the notes, and left a link.
    @Test func whatIsInUseBehindALinkStays() async throws {
        let place = try Place(), folder = try await place.open(), elsewhere = place.root.appending(path: "Elsewhere")
        try await folder.copy(place.file("video"), to: video, largeOver: 0)
        try FileManager.default.moveItem(at: place.folder.appending(path: "Notes"), to: elsewhere)
        try FileManager.default.createSymbolicLink(at: place.folder.appending(path: "Notes"), withDestinationURL: elsewhere)
        try await folder.deleteOlderVersions()
        #expect(try place.inTrash == [])
        #expect(try await folder.text(video) == "video")
        // Its disk isn't there, so nobody can say which ones the notes need.
        try FileManager.default.moveItem(at: elsewhere, to: place.root.appending(path: "Away"))
        await #expect(throws: VersionedFolder.Problem.failed("“Notes”: No such file or directory")) { try await folder.deleteOlderVersions() }
        #expect(try place.inTrash == [])
    }

    /// Its disk isn't there, and a link leads to it. An older version can need the file all the same.
    @Test func aHistoryThatIsNotThereNowKeepsThem() async throws {
        let place = try Place(), disk = place.root.appending(path: "Disk"), away = place.root.appending(path: "Away"), files = FileManager.default
        try files.createDirectory(at: disk, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: place.history.deletingLastPathComponent(), withDestinationURL: disk)
        let first = try await place.open()
        try await first.copy(place.file("video"), to: video, largeOver: 0)
        await first.close()
        try files.moveItem(at: disk, to: away)
        let folder = try await place.open()
        try await folder.remove("Notes/1")
        #expect(try place.inLarge == ["video ~.mov"])
        #expect(await folder.historyProblem == .failed("The operation couldn’t be completed. No such file or directory"))
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.deleteOlderVersions() }
        #expect(try place.inLarge == ["video ~.mov"])
        await folder.close()
        try files.moveItem(at: away, to: disk)
        let again = try await place.open()
        try await again.goBack(to: #require(try await again.versions().last))
        #expect(try await again.text(video) == "video")
    }

    /// On a disk where "Video" and "video" are the same name, it is still the same file.
    @Test func aLargeFileThatGotACapitalLetterIsStillNeeded() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.copy(place.file("video"), to: "video.mov", largeOver: 0)
        let file = try #require(try await folder.url(of: "video.mov")), name = file.lastPathComponent.replacing("video", with: "Video")
        try FileManager.default.moveItem(at: file, to: place.large.appending(path: name))
        try await folder.deleteOlderVersions()
        #expect(try place.inTrash == [])
        #expect(try await folder.text("video.mov") == "video")
    }

    /// Someone deleted it by hand. The program can say so, and the rest of the note is there.
    @Test func aMissingOneIsAnError() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "Notes/1/note.json")
        try await folder.copy(place.file("video"), to: video, largeOver: 0)
        try FileManager.default.removeItem(at: #require(try await folder.url(of: video)))
        #expect(try await folder.files() == [video, "Notes/1/note.json"])
        await #expect(throws: VersionedFolder.Problem.failed("“video.mov”: No such file or directory")) { try await folder.read(video) }
        try await folder.remove("Notes/1")
        #expect(try await folder.files() == [])
        try await folder.deleteOlderVersions()
        #expect(await folder.historyProblem == nil)
    }

    /// Someone changed the line of text, or it can't be read. Its file must not look as if nobody needed it, and a file outside is none of ours.
    @Test(arguments: ["", "../secret 1A2345.txt", "/etc/hosts", "..", nil]) func aDamagedLineDeletesNothing(_ text: String?) async throws {
        let place = try Place(), folder = try await place.openPlain(), secret = place.root.appending(path: "secret 1A2345.txt")
        try await folder.copy(place.file("video"), to: video, largeOver: 0)
        try Data("secret".utf8).write(to: secret)
        if let text { try place.put(text, in: line) } else {
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: place.folder.appending(path: line).path)
        }
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.read(video) }
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.url(of: video) }
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.deleteOlderVersions() }
        try await folder.remove(video)
        #expect(try place.inLarge == ["video ~.mov"])
        #expect(try String(contentsOf: secret, encoding: .utf8) == "secret")
        #expect(try place.inTrash == ["video.mov (large file).txt"])
    }

    /// Such as after someone saved a password in a note: that must not stay because of a video.
    @Test func aDamagedLineKeepsNoOlderVersions() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("password", to: "a")
        try await folder.copy(place.file("video"), to: "b", largeOver: 0)
        await folder.makeVersion()
        try await folder.write("1", to: "a")
        try place.put("?", in: "b (large file).txt")
        await #expect(throws: VersionedFolder.Problem.failed("“b (large file).txt” doesn't name a large file.")) {
            try await folder.deleteOlderVersions()
        }
        #expect(try await folder.titles == ["first: +a +b"])
        #expect(try place.kept("a") == "1")
        #expect(try place.inLarge == ["b ~"])
    }

    // MARK: Names

    @Test func twoOfTheSameNameAreTwoFiles() async throws {
        let place = try Place(), folder = try await place.open()
        for (text, path) in [("one", "1/video.mov"), ("two", "2/video.mov")] {
            try await folder.copy(place.file(text), to: path, largeOver: 0)
        }
        #expect(try place.inLarge == ["video ~.mov", "video ~.mov"])
        await folder.makeVersion()
        // Another one in the same place: an older version has the one that was there.
        try await folder.copy(place.file("three"), to: "1/video.mov", largeOver: 0)
        #expect(try await folder.text("1/video.mov") == "three")
        #expect(try await folder.text("2/video.mov") == "two")
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(try await folder.text("1/video.mov") == "one")
    }

    /// Only its line is in the folder. So macOS would make a folder with its name, and that would hide it.
    @Test func nothingFitsBelowALargeFileEither() async throws {
        let place = try Place(), folder = try await place.open(), video = try place.file("video")
        try await folder.write("1", to: "small")
        try await folder.copy(video, to: "large", largeOver: 0)
        for name in ["small", "large"] {
            let problem = VersionedFolder.Problem.failed("“\(name)” is a file.")
            await #expect(throws: problem) { try await folder.write("1", to: "\(name)/a/b") }
            for limit in [0, Int64.max] { await #expect(throws: problem) { try await folder.copy(video, to: "\(name)/a", largeOver: limit) } }
        }
        #expect(try await folder.files() == ["large", "small"])
        #expect(try await folder.text("large") == "video")
        #expect(try place.inLarge.count == 1)
        // The person has made a folder there by hand. That must not keep the program from saving.
        try FileManager.default.createDirectory(at: place.folder.appending(path: "large"), withIntermediateDirectories: false)
        try await folder.write("1", to: "large/a")
        #expect(place.text("large/a") == "1")
    }

    @Test func aSmallOneTakesThePlaceOfALargeOneAndTheOtherWayRound() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("small", to: "a")
        try await folder.copy(place.file("large"), to: "a", largeOver: 0)
        #expect(try await folder.text("a") == "large")
        #expect(try await folder.files() == ["a"])
        await folder.makeVersion()
        try await folder.write("small again", to: "a")
        #expect(try await folder.text("a") == "small again")
        #expect(try await folder.files() == ["a"] && !place.has("a (large file).txt"))
        await folder.makeVersion()
        #expect(try await folder.titles == ["saved: ~a", "saved: ~a", "first: +a"])
        for (text, back) in [("large", 1), ("small", 3)] {
            try await folder.goBack(to: folder.version(back))
            #expect(try await folder.text("a") == text)
        }
        // Also when the small one is a copy.
        for limit in [0, Int64.max] { try await folder.copy(place.file("copy"), to: "b", largeOver: limit) }
        #expect(try await folder.text("b") == "copy" && !place.has("b (large file).txt"))
    }

    /// A crash can leave both. Then the large one is what was replaced, or what didn't get into its place.
    @Test func aLineNextToItsFileMeansNothing() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.copy(place.file("large"), to: "a", largeOver: 0)
        try place.put("small", in: "a")
        #expect(try await folder.text("a") == "small")
        #expect(try await folder.files() == ["a"])
        #expect(try await folder.url(of: "a")?.path == place.folder.appending(path: "a").path)
        try await folder.remove("a")
        #expect(try await folder.read("a") == nil)
        #expect(try await folder.files() == [])
    }

    @Test func aLargeFileNeverReplacesAFolder() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "Notes/1/note.json")
        await #expect(throws: VersionedFolder.Problem.failed("“Notes” is a folder.")) {
            try await folder.copy(place.file("x"), to: "Notes", largeOver: 0)
        }
        #expect(try await folder.files() == ["Notes/1/note.json"])
        #expect(try place.inLarge == [] && place.inTrash == [])
    }

    @Test(arguments: ["a\nb.mov", "no end", ".hidden", "two.ends.gz", "[x] 50% “é”.mov", "x.\u{301}mov", "x. y", "1F0000.mov", "a:b", "\n"])
    func everyNameWorks(_ name: String) async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.copy(place.file("x"), to: name, largeOver: 0)
        #expect(try await folder.files() == [name])
        #expect(try await folder.text(name) == "x")
        try await folder.remove(name)
        try await folder.deleteOlderVersions()
        #expect(try place.inLarge == [])
        #expect(try place.inTrash.count == 1)
    }

    /// The line of text would have a name that macOS doesn't allow.
    @Test func aFileWithALongNameStaysInTheFolder() async throws {
        let place = try Place(), folder = try await place.open(), name = String(repeating: "x", count: 245) + ".mov"
        try await folder.copy(place.file("video"), to: name, largeOver: 0)
        #expect(place.text(name) == "video")
        #expect(try await folder.files() == [name])
        #expect(try place.inLarge == [])
    }

    @Test func aProgramCanNotWriteALineItself() async throws {
        let place = try Place(), folder = try await place.open()
        await #expect(throws: VersionedFolder.Problem.badPath(line)) { try await folder.write("x", to: line) }
        await #expect(throws: VersionedFolder.Problem.badPath(line)) { try await folder.copy(place.file("x"), to: line) }
        // Without a folder for large files, it is a name like any other.
        let other = try Place(), plain = try await other.open { $0.largeFiles = nil }
        try await plain.write("x", to: line)
        #expect(try await plain.files() == [line])
    }

    // MARK: When it fails

    @Test func aCopyThatFailsLeavesNothing() async throws {
        let place = try Place(), folder = try await place.open(), notes = place.folder.appending(path: "Notes")
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: notes.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: notes.path) }
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.copy(place.file("video"), to: video, largeOver: 0) }
        #expect(try place.inLarge == [])
        // A small one is in its place, and stays: the person locked it.
        try await folder.write("small", to: "a")
        try place.folder.appending(path: "a").lock(true)
        defer { try? place.folder.appending(path: "a").lock(false) }
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.copy(place.file("large"), to: "a", largeOver: 0) }
        #expect(try await folder.text("a") == "small")
        #expect(try place.inLarge == [] && !place.has("a (large file).txt"))
        // Its line can't be written, because a folder is there. The small one must not be gone by then.
        try await folder.write("small", to: "b")
        try place.put("x", in: "b (large file).txt/x")
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.copy(place.file("large"), to: "b", largeOver: 0) }
        #expect(place.text("b") == "small")
        #expect(try place.inLarge == [])
    }

    @Test func aCopyThatIsReadyAfterClosingStaysOutToo() async throws {
        let place = try Place(), isClosed = DispatchSemaphore(value: 0), begun = place.root.appending(path: "begun")
        let folder = try await place.open(Tools(copyItem: { source, copy in
            try Data().write(to: begun)
            isClosed.wait()
            try FileManager.default.copyItem(at: source, to: copy)
        }))
        let source = try place.file("video")
        let copying = Task { try await folder.copy(source, to: "a", largeOver: 0) }
        #expect(try await eventually { FileManager.default.fileExists(atPath: begun.path) })
        await folder.close()
        isClosed.signal()
        await #expect(throws: VersionedFolder.Problem.closed) { try await copying.value }
        #expect(try place.inLarge == [])
    }

    /// It says which one, and the file isn't in the folder.
    @Test func theDiskOfTheLargeFilesIsNotThere() async throws {
        let place = try Place(), folder = try await place.open()
        try FileManager.default.createSymbolicLink(atPath: place.large.path, withDestinationPath: "/Volumes/not there/Large")
        await #expect(throws: VersionedFolder.Problem.failed("“Large Files”: No such file or directory")) {
            try await folder.copy(place.file("video"), to: "a", largeOver: 0)
        }
        #expect(try await folder.files() == [])
        // It holds up nothing else.
        try await folder.write("1", to: "b")
        try await folder.deleteOlderVersions()
        #expect(try await folder.titles == ["first: +b"])
    }

    /// Such as a larger disk, with a link to it. This one keeps the tags of a file in a hidden file next to it.
    @Test func theLargeFilesCanBeOnAnotherDisk() async throws {
        let disk = try Disk("ExFAT"), place = try Place(), copies = OSAllocatedUnfairLock(initialState: [String]())
        let folder = try await place.open(Tools(copyItem: { source, copy in
            copies.withLock { $0.append(copy.path) }
            try FileManager.default.copyItem(at: source, to: copy)
        }))
        try FileManager.default.createSymbolicLink(at: place.large, withDestinationURL: disk.url)
        func names() throws -> [String] {
            let all = try shell("/bin/ls", ["-A", disk.url.path]).split(separator: "\n").filter { $0.contains("mov") }
            return all.map { String($0).replacing(/\ [0-9][A-F][0-9A-F]{4}/, with: " ~") }
        }
        for path in [video, "old.mov"] {
            try await folder.copy(place.file(path), to: path, largeOver: 0)
            try shell("/usr/bin/xattr", ["-w", "test", "1", #require(try await folder.url(of: path)).path])
        }
        #expect(try names() == ["._old ~.mov", "._video ~.mov", "old ~.mov", "video ~.mov"])
        #expect(try await folder.text(video) == video)
        // Copied to that disk at once. From another one, it would be copied again, and that would hold up everyone.
        #expect(copies.withLock { $0 }.allSatisfy { $0.contains("/disk/.TemporaryItems/") })
        try await folder.remove("old.mov")
        try await folder.deleteOlderVersions()
        // The hidden file of the one that is still needed stays with it.
        #expect(try names() == ["._video ~.mov", "video ~.mov"])
        #expect(try place.inTrash.count == 1)
        await folder.close()
        // Without a history, a file goes from that disk to the Trash with its note.
        let plain = try await place.openPlain()
        try await plain.remove("Notes/1")
        #expect(try String(contentsOf: place.trash.appending(path: "1/attachments/video.mov"), encoding: .utf8) == video)
        #expect(try names() == [])
        await plain.close()
    }
}

extension Place {
    /// A file of the person, outside the folder.
    func file(_ text: String) throws -> URL {
        let file = root.appending(path: "source \(UUID().uuidString)")
        try Data(text.utf8).write(to: file)
        return file
    }

    /// The names among the large files, with a "~" for the part that differs each time.
    var inLarge: [String] {
        get throws {
            guard FileManager.default.fileExists(atPath: large.path) else { return [] }
            let names = try FileManager.default.contentsOfDirectory(atPath: large.path)
            return names.map { $0.replacing(/\ [0-9][A-F][0-9A-F]{4}(?=\.[^.]*$|$)/, with: " ~") }.sorted()
        }
    }
}
