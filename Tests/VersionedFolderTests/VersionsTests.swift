import Foundation
import Testing

@testable import VersionedFolder

/// When a version is made, what it is called, and what is in it.
@Suite struct VersionsTests {
    @Test func aVersionIsMadeWhenNothingChangedForTenSeconds() async throws {
        let place = try Place(), clock = TestClock(), folder = try await place.open(clock)
        try await folder.write("1", to: "a")
        clock.move(by: .seconds(9))
        try await folder.write("1", to: "b")
        clock.move(by: .seconds(9))
        // Time for a version that comes too early.
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await folder.titles == [])
        clock.move(by: .seconds(1))
        #expect(try await eventually { try await folder.titles == ["first: +a +b"] })
        try await folder.write("2", to: "a")
        try await folder.remove("b")
        clock.move(by: .seconds(10))
        #expect(try await eventually { try await folder.titles == ["saved: -b ~a", "first: +a +b"] })
        #expect(try await folder.versions().first?.date.timeIntervalSinceNow ?? -100 > -30)
    }

    @Test func aChangeWaitsForFiveMinutesAtMost() async throws {
        let place = try Place(), clock = TestClock(), folder = try await place.open(clock)
        for number in 0..<50 {
            try await folder.write("\(number)", to: "a")
            clock.move(by: .seconds(6))
            guard number == 48 else { continue }
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await folder.titles == [])
        }
        #expect(try await eventually { try await folder.titles == ["first: +a"] })
    }

    @Test func closingMakesAVersion() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.close()
        #expect(try await place.open().titles == ["first: +a"])
    }

    @Test func nothingChangedMakesNoVersion() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        #expect(try await folder.titles == ["first: +a"])
    }

    @Test func aFolderWithoutAHistoryAndAClosedOneHaveNoVersions() async throws {
        let place = try Place(), plain = try await place.openPlain()
        try await plain.write("1", to: "a")
        await plain.makeVersion()
        #expect(try await plain.versions() == [])
        #expect(await plain.historyProblem == nil)
        await plain.close()
        #expect(!FileManager.default.fileExists(atPath: place.history.path) && !place.has(".git"))
        let folder = try await place.open()
        await folder.close()
        await folder.makeVersion()
        await #expect(throws: VersionedFolder.Problem.closed) { try await folder.versions() }
    }

    @Test func aBranchOfThePersonIsListedToo() async throws {
        let place = try Place(), folder = try await place.open()
        #expect(try await folder.branches() == [])
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        let main = try #require(try await folder.branches().first), first = try #require(try await folder.versions().first)
        #expect(main == .init(id: "refs/heads/main", name: "main", isCurrent: true, latest: first))
        // The next version goes where the person has gone.
        try place.gitInTheFolder("switch", "--quiet", "--create", "other")
        try await folder.write("2", to: "a")
        await folder.makeVersion()
        let branches = try await folder.branches()
        #expect(branches.map(\.name) == ["main", "other"])
        #expect(branches.map(\.isCurrent) == [false, true])
        #expect(try await folder.titles == ["saved: ~a", "first: +a"])
        #expect(try await folder.versions(on: main) == [first])
        #expect(try await folder.versions(on: branches[1]) == folder.versions())
        // What the person commits is a version too, with the time when it came there.
        try place.gitInTheFolder(
            "-c", "user.name=x", "-c", "user.email=x@localhost", "commit", "--quiet", "--allow-empty", "--message", "by hand", "--date", "2001-01-01 12:00"
        )
        let newest = try #require(try await folder.versions().first)
        #expect(newest.title == "by hand" && newest.date.timeIntervalSinceNow > -30)
        // A folder without a history has none, and a closed one can't tell.
        #expect(try await place.openAnother().branches() == [])
        await folder.close()
        await #expect(throws: VersionedFolder.Problem.closed) { try await folder.branches() }
    }

    @Test func aFolderThatIsGoneGetsNoVersion() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("x", to: "a")
        await folder.makeVersion()
        let elsewhere = place.root.appending(path: "Elsewhere")
        try FileManager.default.moveItem(at: place.folder, to: elsewhere)
        try FileManager.default.createDirectory(at: place.folder, withIntermediateDirectories: true)
        await folder.makeVersion()
        try FileManager.default.removeItem(at: place.folder)
        try FileManager.default.moveItem(at: elsewhere, to: place.folder)
        #expect(try await folder.titles == ["first: +a"])
    }

    @Test func aTagInFinderIsNoChange() async throws {
        let place = try Place(), log = place.root.appending(path: "log")
        let git = try place.standIn("echo \"$*\" >> '\(log.path)'"), folder = try await place.open(Tools(git: git))
        try await folder.write("1", to: "video.mov")
        await folder.makeVersion()
        #expect(try String(contentsOf: log, encoding: .utf8).contains("update-index"))
        // git compares whole seconds.
        try await Task.sleep(for: .milliseconds(1100))
        try shell("/usr/bin/xattr", ["-w", "com.example.tag", "red", place.folder.appending(path: "video.mov").path])
        try FileManager.default.removeItem(at: log)
        await folder.makeVersion()
        // It isn't read again: it can be large, or only in iCloud.
        #expect(try !String(contentsOf: log, encoding: .utf8).contains("update-index"))
        #expect(try await folder.versions().count == 1)
    }

    /// git 2.54 fails when it reads a small new file and then one over 1 MB in the same run.
    @Test func aPhotoGetsAVersionTogetherWithItsNote() async throws {
        let place = try Place(), folder = try await place.open(), photo = Data(count: 1_048_577)
        try await folder.write("a note", to: "Notes/1/note.json")
        try await folder.write(photo, to: "Notes/1/photo.jpg")
        await folder.makeVersion()
        #expect(await folder.historyProblem == nil)
        #expect(try await folder.titles == ["first: +Notes/1/note.json +Notes/1/photo.jpg"])
        try await folder.remove("Notes/1")
        try await folder.goBack(to: #require(try await folder.versions().first))
        #expect(try await folder.read("Notes/1/photo.jpg") == photo)
    }

    /// Such as one that names each of 20,000 new files. macOS gives a program 1 MB for its arguments.
    @Test func aLongTitleDoesNotStopTheVersions() async throws {
        let place = try Place(), title = String(repeating: "Notes/1/note.json, ", count: 60_000) + "and more"
        let folder = try await place.open { $0.title = { _, _ in title } }
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        #expect(await folder.historyProblem == nil)
        #expect(try await folder.titles == [title])
    }

    // MARK: What someone else changed

    @Test func whatChangedWhileItWasClosedIsFound() async throws {
        let place = try Place(), first = try await place.open()
        try await first.write("1", to: "a")
        await first.close()
        try place.put("by hand", in: "a")
        let clock = TestClock(), folder = try await place.open(clock)
        clock.move(by: .seconds(10))
        #expect(try await eventually { try await folder.titles == ["found: ~a", "first: +a"] })
    }

    @Test func aTitleSaysThatSomeoneElseChangedSomething() async throws {
        let place = try Place(), folder = try await place.open()
        for path in ["a", "b"] { try await folder.write("1", to: path) }
        await folder.makeVersion()
        try await folder.write("2", to: "a")
        await folder.makeVersion()
        try await folder.write("3", to: "a")
        try place.put("by hand", in: "b")
        await folder.makeVersion()
        try await folder.write("4", to: "a")
        try place.put("by hand, later", in: "a")
        await folder.makeVersion()
        #expect(try await folder.titles == ["found: ~a", "found: ~a ~b", "saved: ~a", "first: +a +b"])
    }

    @Test func aFileCanBecomeAFolderAndAFolderAFile() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try FileManager.default.removeItem(at: place.folder.appending(path: "a"))
        try place.put("2", in: "a/b")
        await folder.makeVersion()
        try FileManager.default.removeItem(at: place.folder.appending(path: "a"))
        try place.put("3", in: "a")
        await folder.makeVersion()
        #expect(try await folder.titles == ["found: +a -a/b", "found: +a/b -a", "first: +a"])
    }

    /// Such as to another disk. git keeps the link, and not what is behind it.
    @Test func aFolderThatBecameALinkDoesNotStopTheVersions() async throws {
        let place = try Place(), folder = try await place.open(), note = "Notes/1/note.json", elsewhere = place.root.appending(path: "Elsewhere")
        try await folder.write("1", to: note)
        await folder.makeVersion()
        try FileManager.default.moveItem(at: place.folder.appending(path: "Notes"), to: elsewhere)
        try FileManager.default.createSymbolicLink(at: place.folder.appending(path: "Notes"), withDestinationURL: elsewhere)
        try await folder.write("1", to: "b")
        await folder.makeVersion()
        #expect(await folder.historyProblem == nil)
        #expect(try await folder.titles == ["found: +Notes +b -\(note)", "first: +\(note)"])
        // The program goes on with what is behind it.
        #expect(try await folder.files() == [note, "b"])
        try await folder.write("2", to: note)
        #expect(try String(contentsOf: elsewhere.appending(path: "1/note.json"), encoding: .utf8) == "2")
        #expect(try place.inTrash == [])
        // Going back changes nothing there, and brings the folder back. Going forward again brings the link.
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(place.text(note) == "1")
        #expect(try String(contentsOf: elsewhere.appending(path: "1/note.json"), encoding: .utf8) == "2")
        try await folder.goBack(to: folder.version(1))
        #expect(place.text(note) == "2")
        // Meanwhile, another file was there, so nobody can say whose this one is.
        try await folder.write("3", to: note)
        #expect(try place.inTrash == ["note.json"])
        // No version has what is behind it, so that goes to the Trash. The link alone is in one.
        try await folder.remove("Notes/1")
        #expect(try place.inTrash == ["1", "1/note.json", "note.json"])
        try await folder.remove("Notes")
        #expect(FileManager.default.fileExists(atPath: elsewhere.path) && !place.has("Notes"))
        #expect(try place.inTrash == ["1", "1/note.json", "note.json"])
        #expect(await folder.historyProblem == nil)
    }

    /// Before the next version, git still knows the files of the folder that was there.
    @Test func aLinkThatTookThePlaceOfAFolderCanBeRemovedAtOnce() async throws {
        let place = try Place(), folder = try await place.open(), notes = place.folder.appending(path: "Notes")
        try await folder.write("1", to: "Notes/1/note.json")
        await folder.makeVersion()
        try FileManager.default.moveItem(at: notes, to: place.root.appending(path: "Elsewhere"))
        try FileManager.default.createSymbolicLink(at: notes, withDestinationURL: place.root.appending(path: "Elsewhere"))
        try await folder.remove("Notes")
        #expect(await folder.historyProblem == nil)
        #expect(try place.inTrash == [])
        #expect(try await folder.titles == ["found: +Notes -Notes/1/note.json", "first: +Notes/1/note.json"])
    }

    // MARK: What stays out

    /// Nothing in it was removed.
    @Test func whatCanNotBeReachedStaysInTheVersions() async throws {
        let place = try Place(), folder = try await place.open(), notes = place.folder.appending(path: "Notes").path
        try await folder.write("1", to: "Notes/1/note.json")
        await folder.makeVersion()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: notes)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: notes) }
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        #expect(await folder.historyProblem == nil)
        #expect(try await folder.titles == ["saved: +a", "first: +Notes/1/note.json"])
    }

    /// The same, right after git has seen that the file changed.
    @Test func whatCanSuddenlyNotBeReachedStaysToo() async throws {
        let place = try Place(), notes = place.folder.appending(path: "Notes").path, isTime = place.root.appending(path: "is time")
        let git = try place.standIn("case \"$*\" in *ls-files*) [ -e '\(isTime.path)' ] && chmod 0 '\(notes)';; esac")
        let folder = try await place.open(Tools(git: git))
        try await folder.write("1", to: "Notes/1/note.json")
        await folder.makeVersion()
        try await folder.write("2", to: "Notes/1/note.json")
        try Data().write(to: isTime)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: notes) }
        await folder.makeVersion()
        #expect(try await folder.titles == ["first: +Notes/1/note.json"])
        #expect(await folder.historyProblem == nil)
    }

    @Test func largeFilesAndTheFilesOfFinderStayOut() async throws {
        let place = try Place(), folder = try await place.open { $0.largestFile = 10 }
        try await folder.write("12345678901", to: "large")
        try await folder.write("1234567890", to: "small")
        for name in [".DS_Store", "._small"] { try place.put("x", in: "Notes/\(name)") }
        await folder.makeVersion()
        #expect(try await folder.titles == ["first: +small"])
        // It grew too large: the version keeps the small one.
        try await folder.write("12345678901", to: "small")
        await folder.makeVersion()
        #expect(try await folder.versions().count == 1)
        #expect(await folder.historyProblem == nil)
    }

    @Test func aFileThatCanNotBeReadDoesNotStopTheOthers() async throws {
        let place = try Place(), folder = try await place.open()
        try place.put("x", in: "closed")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: place.folder.appending(path: "closed").path)
        try FileManager.default.createSymbolicLink(at: place.folder.appending(path: "link"), withDestinationURL: URL(filePath: "/nowhere"))
        try place.put("1", in: "a")
        await folder.makeVersion()
        #expect(await folder.historyProblem == nil)
        #expect(try await folder.titles == ["first: +a +link"])
    }

    /// Such as most USB sticks. macOS keeps the tags of a file in a second one there, and every file looks like a program.
    @Test func aFolderThatMovesToADiskWithoutRightsStaysTheSame() async throws {
        let place = try Place(), folder = try await place.open()
        for number in 1...3 { try await folder.write("1", to: "Notes/\(number)/note.json") }
        await folder.close()
        let disk = try Disk("ExFAT"), there = disk.url.appending(path: "Data")
        try FileManager.default.copyItem(at: place.folder, to: there)
        try shell("/usr/bin/xattr", ["-w", "com.example.tag", "red", there.appending(path: "Notes/1/note.json").path])
        let moved = try await VersionedFolder.open(there, settings: place.settings)
        await moved.makeVersion()
        #expect(await moved.historyProblem == nil)
        #expect(try await moved.titles == ["first: +Notes/1/note.json +Notes/2/note.json +Notes/3/note.json"])
        #expect(try await moved.files() == ["Notes/1/note.json", "Notes/2/note.json", "Notes/3/note.json"])
        await moved.close()
    }
}
