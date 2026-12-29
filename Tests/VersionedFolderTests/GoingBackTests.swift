import Foundation
import Testing
import os

@testable import VersionedFolder

@Suite struct GoingBackTests {
    @Test func everythingIsAsItWasAndNothingIsLost() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "Notes/1/note.json")
        try await folder.write("picture", to: "Notes/1/attachments/a.png")
        try await folder.write("1", to: "reminders.json")
        await folder.makeVersion()
        try await folder.remove("Notes/1")
        try await folder.write("2", to: "reminders.json")
        try await folder.write("1", to: "Notes/2/note.json")

        // Before the quiet moment: what is there now has no version yet.
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(try await folder.files() == ["Notes/1/attachments/a.png", "Notes/1/note.json", "reminders.json"])
        #expect(place.text("reminders.json") == "1")
        #expect(place.text("Notes/1/attachments/a.png") == "picture")
        #expect(try await folder.versions().count == 3)
        #expect(try await folder.titles.first?.hasPrefix("went back: ") == true)
        #expect(try place.git("rev-parse", "HEAD^{tree}") == place.git("rev-parse", "HEAD~2^{tree}"))

        // And forward again.
        try await folder.goBack(to: folder.version(1))
        #expect(try await folder.files() == ["Notes/2/note.json", "reminders.json"])
        #expect(place.text("reminders.json") == "2")
        // The program goes on with these files as if they were its own.
        try await folder.write("3", to: "reminders.json")
        await folder.makeVersion()
        #expect(try await folder.titles.first == "saved: ~reminders.json")
        #expect(try place.inTrash == [])
    }

    @Test func theDateOfTheVersionIsInTheCause() async throws {
        let place = try Place()
        let folder = try await place.open { $0.title = { cause, _ in if case .wentBack(let date) = cause { "back to \(date.timeIntervalSince1970)" } else { "x" } } }
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try await folder.write("2", to: "a")
        let old = try #require(try await folder.versions().last)
        try await folder.goBack(to: old)
        #expect(try await folder.titles.first == "back to \(old.date.timeIntervalSince1970)")
    }

    @Test func everyByteComesBack() async throws {
        let place = try Place(), folder = try await place.open()
        let files: [String: Data] = [
            "windows.txt": Data("one\r\ntwo\r\n".utf8), "mixed.txt": Data("one\r\ntwo\n$Id$".utf8), "all bytes": Data(0...255), "empty": Data(),
            ".gitattributes": Data("* text eol=lf ident working-tree-encoding=UTF-16\n".utf8), ".gitignore": Data("*\n".utf8), "x.log": Data("log".utf8),
        ]
        for (path, data) in files { try await folder.write(data, to: path) }
        await folder.makeVersion()
        for path in files.keys { try await folder.remove(path) }
        #expect(try await folder.files() == [])
        try await folder.goBack(to: #require(try await folder.versions().last))
        for (path, data) in files { #expect(try await folder.read(path) == data, "\(path)") }
    }

    /// With the same letter in one piece and in two, as macOS and other systems write it.
    static let names = ["\u{E9}.txt", "e\u{301}2.txt", "😀.txt", "100%.txt", "%20.txt", "a b .txt", "video [1].mov", "new\nline", "-dash", "a\\b", "x:y", "#a", "*", "\"q\""]

    @Test func aScriptStaysAScript() async throws {
        let place = try Place(), folder = try await place.open(), script = place.folder.appending(path: "script")
        try place.put("x", in: "script")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        await folder.makeVersion()
        try await folder.remove("script")
        try await folder.goBack(to: folder.version(0))
        #expect(FileManager.default.isExecutableFile(atPath: script.path))
    }

    @Test func aLinkThatLeadsNowhereComesBack() async throws {
        let place = try Place(), folder = try await place.open(), link = place.folder.appending(path: "link").path, target = "/Volumes/not there/a"
        func leads() -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: link) }
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target)
        await folder.makeVersion()
        try await folder.remove("link")
        try await folder.goBack(to: folder.version(0))
        #expect(leads() == target)
        try await folder.goBack(to: folder.version(1))
        #expect(leads() == nil)
        #expect(try place.inTrash == [])
    }

    @Test func namesKeepTheirCharacters() async throws {
        let place = try Place(), folder = try await place.open()
        for name in Self.names { try await folder.write(name, to: "Notes/\(name)") }
        #expect(try await folder.files(in: "Notes") == Self.names.map { "Notes/\($0)" }.sorted())
        for name in Self.names { #expect(try await folder.text("Notes/\(name)") == name) }
        try await folder.remove("Notes")
        #expect(try place.inTrash == [])
        try await folder.goBack(to: #require(try await folder.versions().last))
        for name in Self.names { #expect(try await folder.text("Notes/\(name)") == name) }
        // One by one, so that each name is found in the history.
        for name in Self.names { try await folder.remove("Notes/\(name)") }
        #expect(try place.inTrash == [])
        #expect(try await folder.files() == [])
    }

    @Test func aFileThatIsAFolderNowComesBack() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try await folder.remove("a")
        try await folder.write("2", to: "a/b")
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(place.text("a") == "1")
        try await folder.goBack(to: folder.version(1))
        #expect(try await folder.files() == ["a/b"])
    }

    /// The program did both. And macOS gives a folder a size too, of 64 bytes and more, but it is no large file.
    @Test func whereAFolderIsNowTheFileIsGone() async throws {
        let place = try Place(), folder = try await place.open { $0.largestFile = 10 }
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try await folder.remove("a")
        try await folder.write("2", to: "a/b")
        await folder.makeVersion()
        #expect(await folder.historyProblem == nil)
        #expect(try await folder.titles == ["saved: +a/b -a", "first: +a"])
        // The same by hand.
        let item = place.folder.appending(path: "a/b")
        try FileManager.default.removeItem(at: item)
        try FileManager.default.createDirectory(at: item, withIntermediateDirectories: false)
        await folder.makeVersion()
        #expect(try await folder.titles.first == "found: -a/b")
    }

    @Test func aFileSurvivesWhenOnlyTheCaseOfItsNameChanged() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "Foo.txt")
        await folder.makeVersion()
        try FileManager.default.moveItem(at: place.folder.appending(path: "Foo.txt"), to: place.folder.appending(path: "foo.txt"))
        try await folder.write("2", to: "foo.txt")
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(try await folder.files().count == 1)
        #expect(place.text("Foo.txt") == "1")
        // The version with the change doesn't have two names for the one file. So the person can go there again.
        try await folder.goBack(to: folder.version(1))
        #expect(place.text("Foo.txt") == "2")
    }

    /// On most disks, both names are the same file. What comes back must not be taken away with the other name.
    @Test func aFileWhoseNameHadOtherCapitalsComesBack() async throws {
        let place = try Place(), folder = try await place.open()
        let older = ["Photo.JPG", "Notes/1/A.txt", "Notes/1/b.txt"], newer = ["photo.jpg", "notes/1/a.txt", "notes/1/b.txt"]
        for (text, paths) in [("older", older), ("newer", newer)] {
            for path in paths { try await folder.write(text, to: path) }
            await folder.makeVersion()
            for path in text == "older" ? ["Photo.JPG", "Notes"] : [] { try await folder.remove(path) }
            await folder.makeVersion()
        }
        // Finder's file must not keep the folder there with its new name.
        try place.put("x", in: "notes/.DS_Store")
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(try await folder.files() == older.sorted())
        for path in older { #expect(try await folder.text(path) == "older") }
        #expect(try place.git("rev-parse", "HEAD^{tree}") == place.git("rev-parse", "HEAD~3^{tree}"))
        #expect(try place.inTrash == [])
        try await folder.goBack(to: folder.version(1))
        #expect(try await folder.files() == newer.sorted())
        for path in newer { #expect(try await folder.text(path) == "newer") }
    }

    @Test func goingBackToAnEmptyFolder() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try await folder.remove("a")
        await folder.makeVersion()
        let empty = try #require(try await folder.versions().first)
        try await folder.goBack(to: empty)
        #expect(try await folder.versions().count == 2)
        try await folder.write("2", to: "a")
        try await folder.goBack(to: empty)
        #expect(try await folder.files() == [])
        #expect(try await folder.titles.first == "went back: -a")
    }

    @Test func aFolderThatWasDeletedIsPutBack() async throws {
        let place = try Place(), first = try await place.open()
        for path in ["Notes/1/note.json", "reminders.json"] { try await first.write("1", to: path) }
        await first.close()
        try FileManager.default.removeItem(at: place.folder)
        await #expect(throws: VersionedFolder.Problem.notFound) { try await VersionedFolder.open(place.folder, settings: place.settings) }
        let folder = try await VersionedFolder.create(place.folder, settings: place.settings)
        try await folder.goBack(to: #require(try await folder.versions().first))
        #expect(try await folder.files() == ["Notes/1/note.json", "reminders.json"])
        #expect(try await folder.titles.last == "first: +Notes/1/note.json +reminders.json")
    }

    @Test func largeFilesAreNeverLost() async throws {
        let place = try Place(), folder = try await place.open { $0.largestFile = 10 }
        try await folder.write("small", to: "grew")
        try await folder.write("small", to: "gone")
        await folder.makeVersion()
        try await folder.write("12345678901", to: "grew")
        try await folder.write("12345678901", to: "always large")
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(place.text("grew") == "small")
        #expect(place.text("always large") == "12345678901")
        #expect(try place.inTrash == ["grew (replaced)"])
    }

    /// The large one is in the version, and one that is too large for any version has taken its place since then.
    @Test func aLargeFileIsNotHiddenByAnotherOne() async throws {
        let place = try Place(), folder = try await place.open { $0.largestFile = 100 }
        try await folder.copy(place.file("the older video"), to: "1/video.mov", largeOver: 0)
        await folder.makeVersion()
        try place.put(String(repeating: "newer", count: 21), in: "1/video.mov")
        try await folder.goBack(to: folder.version(0))
        #expect(try await folder.text("1/video.mov") == "the older video")
        #expect(try await folder.files() == ["1/video.mov"])
        #expect(try place.inTrash == ["video (replaced).mov"])
    }

    /// A folder has its name now: an empty one, and one with something that no version has. git only sees that a line of text comes back.
    @Test func aLargeFileIsNotHiddenByAFolder() async throws {
        let place = try Place(), folder = try await place.open { $0.largestFile = 100 }
        for path in ["a", "b"] { try await folder.copy(place.file("the older video"), to: path, largeOver: 0) }
        await folder.makeVersion()
        for path in ["a", "b"] {
            try await folder.remove(path)
            try await folder.write("1", to: "\(path)/1")
        }
        try await folder.remove("a/1")
        try await folder.write(String(repeating: "newer", count: 21), to: "b/2")
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(try await folder.files() == ["a", "b"])
        #expect(try await [folder.text("a"), folder.text("b")] == ["the older video", "the older video"])
        #expect(try place.inTrash == ["b (replaced)", "b (replaced)/1", "b (replaced)/2"])
    }

    /// A file is where a folder was, or the other way round, or its name has other capitals.
    @Test func whatIsInTheWayAndInNoVersionGoesToTheTrash() async throws {
        let place = try Place(), folder = try await place.open { $0.largestFile = 10 }, old = ["a", "b/old", "name", "project", "repository/old"]
        for path in old { try await folder.write("1", to: path) }
        await folder.makeVersion()
        for path in ["a", "b", "name", "project", "repository"] { try await folder.remove(path) }
        await folder.makeVersion()
        try await folder.write("small", to: "a/small")
        for path in ["a/large", "a/deep/large", "b", "Name", "not in the way"] { try await folder.write("too large for git", to: path) }
        for path in ["project", "repository"] {
            try shell("/usr/bin/git", ["init", "-q", place.folder.appending(path: path).path])
            try place.put("x", in: "\(path)/readme")
        }
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(old.map(place.text) == ["1", "1", "1", "1", "1"])
        #expect(place.has("not in the way"))
        let inTrash = try place.inTrash.filter { !$0.contains(".git") }
        #expect(inTrash == [
            "a (replaced)", "a (replaced)/deep", "a (replaced)/deep/large", "a (replaced)/large", "a (replaced)/small", "b (replaced)", "name (replaced)",
            "project (replaced)", "project (replaced)/readme", "repository (replaced)", "repository (replaced)/readme",
        ])
    }

    /// git knows its files, so it doesn't say that this is a repository. But no version has what is in the `.git`.
    @Test func aRepositoryWhereAFileComesBackGoesToTheTrash() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "project")
        await folder.makeVersion()
        try await folder.remove("project")
        try await folder.write("1", to: "project/readme")
        await folder.makeVersion()
        try shell("/usr/bin/git", ["init", "-q", place.folder.appending(path: "project").path])
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(place.text("project") == "1")
        #expect(try place.inTrash.contains("project (replaced)/.git/HEAD"))
    }

    /// With `git add`, the person can put another repository into a version. git then keeps the name of its commit, and its files stay where they are.
    @Test func aRepositoryThatThePersonCommittedStays() async throws {
        let place = try Place(), folder = try await place.open()
        func commit(_ text: String) throws {
            try place.put(text, in: "project/readme")
            for path in ["project", "."] {
                let git = ["-C", place.folder.appending(path: path).path, "-c", "user.name=x", "-c", "user.email=x@localhost"]
                for arguments in [["add", "--all"], ["commit", "--quiet", "--message", "by hand: \(text)"]] { try shell("/usr/bin/git", git + arguments) }
            }
        }
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try shell("/usr/bin/git", ["init", "-q", place.folder.appending(path: "project").path])
        for text in ["2", "3"] {
            try await folder.write(text, to: "a")
            try commit(text)
        }
        #expect(try await folder.titles == ["by hand: 3", "by hand: 2", "first: +a"])
        for (back, text) in [(1, "2"), (3, "1"), (2, "3")] {
            try await folder.goBack(to: folder.version(back))
            #expect(place.text("a") == text)
            #expect(place.text("project/readme") == "3" && place.has("project/.git/HEAD"))
        }
        #expect(try place.inTrash == [])
        #expect(await folder.historyProblem == nil)
    }

    /// git doesn't say that it leaves this name out. Windows could take it for `.git`.
    @Test func whatGitNeverTellsGoesToTheTrash() async throws {
        let place = try Place(), first = try await place.open()
        try await first.write("1", to: "a")
        await first.makeVersion()
        try await first.remove("a")
        try await first.write("1", to: "a/b")
        await first.close()
        try place.put("by hand", in: "a/git~1")
        let folder = try await place.open()
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(place.text("a") == "1")
        #expect(try place.inTrash == ["a (replaced)", "a (replaced)/b", "a (replaced)/git~1"])
    }

    /// Right before the exchange, in another app.
    @Test func whatSomeoneSavesMeanwhileGoesToTheTrash() async throws {
        let place = try Place()
        let git = try place.standIn("case \"$*\" in *checkout-index*) for name in a b; do echo 'by hand' > '\(place.folder.path)'/$name; done;; esac")
        let folder = try await place.open(Tools(git: git))
        for path in ["a", "b/c"] { try await folder.write("1", to: path) }
        await folder.makeVersion()
        try await folder.write("2", to: "a")
        try await folder.remove("b")
        try await folder.goBack(to: #require(try await folder.versions().last))
        #expect(place.text("a") == "1")
        #expect(place.text("b/c") == "1")
        #expect(try place.inTrash == ["a (replaced)", "b (replaced)"])
        for name in try FileManager.default.contentsOfDirectory(atPath: place.trash.path) {
            #expect(try String(contentsOf: place.trash.appending(path: name), encoding: .utf8) == "by hand\n")
        }
    }

    @Test func withoutATrashWhatIsInTheWayStays() async throws {
        let place = try Place()
        let folder = try await place.open {
            $0.largestFile = 10
            $0.trash = { _ in throw CocoaError(.featureUnsupported) }
        }
        try await folder.write("small", to: "grew.txt")
        await folder.makeVersion()
        try await folder.write("12345678901", to: "grew.txt")
        try await folder.goBack(to: folder.version(0))
        let files = try await folder.files()
        #expect(files.count == 2 && files[0].hasPrefix("grew (replaced 20") && files[0].hasSuffix(").txt") && files[1] == "grew.txt")
        #expect(files.map(place.text) == ["12345678901", "small"])
    }

    @Test func aVersionOfAnotherBranchComesBackOnThisOne() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try place.gitInTheFolder("switch", "--quiet", "--create", "other")
        try await folder.write("2", to: "a")
        try await folder.write("2", to: "b")
        await folder.makeVersion()
        try place.gitInTheFolder("switch", "--quiet", "main")
        #expect(try await folder.files() == ["a"])
        let other = try #require(try await folder.branches().last)
        try await folder.goBack(to: other.latest)
        #expect(try await [folder.text("a"), folder.text("b")] == ["2", "2"])
        #expect(try await folder.titles == ["went back: +b ~a", "first: +a"])
        #expect(try await folder.versions(on: other).count == 2)
    }

    @Test func whenItFailsTheFolderStaysAsItWas() async throws {
        let place = try Place()
        // Its words name the place where the older files are made. The person doesn't know that one.
        let git = try place.standIn(#"case "$*" in *checkout-index*) for a; do case "$a" in --prefix=*) echo "fatal: no space for '${a#*=}a'" >&2;; esac; done; exit 1;; esac"#)
        let folder = try await place.open(Tools(git: git))
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try await folder.write("2", to: "a")
        await #expect(throws: VersionedFolder.Problem.history(.failed("no space for 'a'"))) { try await folder.goBack(to: folder.version(0)) }
        #expect(place.text("a") == "2")
        try await folder.write("3", to: "a")
        await folder.makeVersion()
        #expect(try await folder.titles == ["saved: ~a", "saved: ~a", "first: +a"])
    }

    /// The person locked it, so it stays. The others must not go back without it.
    @Test func aFileThatIsLockedInFinderStopsItAsAWhole() async throws {
        let place = try Place(), folder = try await place.open(), locked = place.folder.appending(path: "b")
        for text in ["1", "2"] {
            for path in ["a", "b", "c"] { try await folder.write(text, to: path) }
            await folder.makeVersion()
        }
        let first = try #require(try await folder.versions().last)
        try locked.lock(true)
        defer { try? locked.lock(false) }
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.goBack(to: first) }
        #expect(["a", "b", "c"].map(place.text) == ["2", "2", "2"])
        await folder.makeVersion()
        #expect(await folder.historyProblem == nil)
        #expect(try await folder.versions().count == 2)
        try locked.lock(false)
        try await folder.goBack(to: first)
        #expect(["a", "b", "c"].map(place.text) == ["1", "1", "1"])
    }

    /// The older version doesn't have it.
    @Test func aLockedFileThatHasToGoStopsItToo() async throws {
        let place = try Place(), folder = try await place.open(), locked = place.folder.appending(path: "b")
        for path in ["a", "b"] {
            try await folder.write("1", to: path)
            await folder.makeVersion()
        }
        try locked.lock(true)
        defer { try? locked.lock(false) }
        let problem = VersionedFolder.Problem.failed("“b”: Operation not permitted")
        await #expect(throws: problem) { try await folder.goBack(to: folder.version(1)) }
        #expect(try await folder.files() == ["a", "b"])
        #expect(try await folder.versions().count == 2)
    }

    /// All files are in their places, but git can't take the folder for that version.
    @Test func whenGitFailsAtTheEndEverythingIsPutBack() async throws {
        let place = try Place(), git = try place.standIn(#"case "$*" in *--reset*) echo "fatal: no space" >&2; exit 1;; esac"#)
        let folder = try await place.open(Tools(git: git)) { $0.largestFile = 10 }
        for path in ["a", "grew"] { try await folder.write("1", to: path) }
        await folder.makeVersion()
        try await folder.write("2", to: "a")
        try await folder.write("too large for git", to: "grew")
        await #expect(throws: VersionedFolder.Problem.history(.failed("no space"))) { try await folder.goBack(to: folder.version(0)) }
        #expect(["a", "grew"].map(place.text) == ["2", "too large for git"])
        #expect(try await folder.files() == ["a", "grew"])
        #expect(try place.inTrash == [])
    }

    /// The last file can't be replaced, after one of each kind.
    @Test func whenItFailsAtTheEndEverythingIsPutBack() async throws {
        let place = try Place(), folder = try await place.open { $0.largestFile = 100 }, locked = place.folder.appending(path: "z")
        let older = ["changed", "file", "folder/1", "gone/deep/1", "grew", "z"]
        for path in older { try await folder.write("1", to: path) }
        try await folder.copy(place.file("the older video"), to: "video.mov", largeOver: 0)
        await folder.makeVersion()
        for path in ["file", "folder", "gone", "video.mov"] { try await folder.remove(path) }
        for path in ["changed", "file/small", "folder", "new/deep/1", "z"] { try await folder.write("2", to: path) }
        for path in ["file/large", "grew", "video.mov"] { try await folder.write(String(repeating: "newer", count: 21), to: path) }
        await folder.makeVersion()
        func now() throws -> [String: String?] {
            let paths = try FileManager.default.subpathsOfDirectory(atPath: place.folder.path)
            return Dictionary(uniqueKeysWithValues: paths.map { ($0, place.text($0)) })
        }
        let before = try now()
        try locked.lock(true)
        defer { try? locked.lock(false) }
        let first = try #require(try await folder.versions().last), problem = VersionedFolder.Problem.failed("“z”: Operation not permitted")
        await #expect(throws: problem) { try await folder.goBack(to: first) }
        #expect(try now() == before)
        #expect(try place.inTrash == [])
        try locked.lock(false)
        try await folder.goBack(to: first)
        #expect(try await folder.files() == (older + ["video.mov"]).sorted())
        #expect(older.map(place.text) == older.map { _ in "1" })
        #expect(try await folder.text("video.mov") == "the older video")
        #expect(try place.inTrash.filter { !$0.contains("/") } == ["file (replaced)", "grew (replaced)", "video (replaced).mov"])
    }

    /// Another app can look for one at any moment. And so a crash leaves the old file or the new one.
    @Test func noFileIsMissingWhileItGoesBack() async throws {
        let place = try Place(), folder = try await place.open(), paths = (1...200).map { "\($0)" }
        for text in ["1", "2"] {
            for path in paths { try place.put(text, in: path) }
            await folder.makeVersion()
        }
        let looks = OSAllocatedUnfairLock(initialState: (isOver: false, rounds: 0, missing: 0)), files = paths.map { place.folder.appending(path: $0).path }
        DispatchQueue.global().async {
            while !looks.withLock({ $0.isOver }) {
                let missing = files.filter { access($0, F_OK) != 0 }.count
                looks.withLock { ($0.rounds, $0.missing) = ($0.rounds + 1, $0.missing + missing) }
            }
        }
        try await folder.goBack(to: folder.version(1))
        let (_, rounds, missing) = looks.withLock { $0.isOver = true; return $0 }
        #expect(rounds > 0 && missing == 0)
        #expect(paths.allSatisfy { place.text($0) == "1" })
    }

    /// The older files are made in another place first.
    @Test(arguments: [0, 2_000_000]) func aFullDiskStopsItBeforeItBegins(_ space: Int) async throws {
        let disk = try Disk("APFS"), place = try Place(on: disk.url), folder = try await place.open()
        let new = Data((0..<5_000_000).map { _ in UInt8.random(in: 0...255) })
        try await folder.write(new + new.prefix(1_000_000), to: "a")
        await folder.makeVersion()
        try await folder.remove("a")
        try await folder.write(new, to: "z")
        await folder.makeVersion()
        let filler = disk.url.appending(path: "filler")
        try new.prefix(space).write(to: disk.url.appending(path: "space"))
        try Data().write(to: filler)
        let handle = try FileHandle(forWritingTo: filler)
        // APFS keeps some space back until all is on the disk.
        for size in [1_000_000, 100_000, 10_000] { while (try? handle.write(contentsOf: new.prefix(size))) != nil { try? handle.synchronize() } }
        try? handle.close()
        try FileManager.default.removeItem(at: disk.url.appending(path: "space"))
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.goBack(to: folder.version(1)) }
        #expect(try await folder.files() == ["z"])
        #expect(try await folder.read("z") == new)
        #expect(try await folder.versions().count == 2)
        await folder.close()
    }

    @Test func withoutAHistoryThereIsNoWayBack() async throws {
        let place = try Place(), folder = try await place.open { $0.history = nil }
        let version = VersionedFolder.Version(id: "1234", date: .now, title: "x")
        await #expect(throws: VersionedFolder.Problem.failed("There are no older versions.")) { try await folder.goBack(to: version) }
        try await folder.deleteOlderVersions()
        await folder.close()
        await #expect(throws: VersionedFolder.Problem.closed) { try await folder.goBack(to: version) }
        await #expect(throws: VersionedFolder.Problem.closed) { try await folder.deleteOlderVersions() }
    }

    @Test func aVersionThatIsNotThereChangesNothing() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        let version = VersionedFolder.Version(id: String(repeating: "1", count: 40), date: .now, title: "x")
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.goBack(to: version) }
        #expect(place.text("a") == "1")
        // Making versions still works.
        #expect(await folder.historyProblem == nil)
    }

    @Test func deletingOlderVersionsStartsAnew() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("password", to: "a")
        await folder.makeVersion()
        let secret = try place.git("rev-parse", "HEAD:a").trimmingCharacters(in: .newlines)
        try place.gitInTheFolder("branch", "other")
        try await folder.write("2", to: "a")
        try await folder.deleteOlderVersions()
        #expect(try await folder.titles == ["first: +a"])
        #expect(try await folder.branches().map(\.name) == ["main"])
        #expect(throws: (any Error).self) { try place.git("cat-file", "-e", secret) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.history.deletingLastPathComponent().path) == ["1234.git"])
        try await folder.write("3", to: "a")
        await folder.makeVersion()
        #expect(try await folder.titles == ["saved: ~a", "first: +a"])
    }

    @Test func nobodyDeletesTheHistoryThatAnotherUses() async throws {
        let place = try Place(), folder = try await place.open(), copy = place.root.appending(path: "Copy")
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try FileManager.default.copyItem(at: place.folder, to: copy)
        let other = try await VersionedFolder.open(copy, settings: place.settings)
        await #expect(throws: VersionedFolder.Problem.history(.inUse)) { try await other.deleteOlderVersions() }
        #expect(try await folder.titles == ["first: +a"])
        // The new history is as much in use as the old one.
        try await folder.deleteOlderVersions()
        await other.makeVersion()
        #expect(await other.historyProblem == .inUse)
    }

    @Test(arguments: Place.partsOfAHistory) func aDamagedHistoryCanStartAnew(_ part: String) async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try place.damage(part)
        try await folder.write("2", to: "a")
        try await folder.deleteOlderVersions()
        #expect(await folder.historyProblem == nil)
        #expect(try await folder.titles == ["first: +a"])
        #expect(try place.kept("a") == "2")
    }
}
