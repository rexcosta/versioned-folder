import Foundation
import Testing

@testable import VersionedFolder

/// A folder without older versions.
@Suite struct FilesTests {
    @Test func whatWasWrittenIsRead() async throws {
        let place = try Place(), folder = try await place.openPlain()
        try await folder.write("one", to: "b.json")
        try await folder.write("two", to: "Notes/1/note.json")
        try await folder.write("three", to: "b.json")
        #expect(try await folder.text("b.json") == "three")
        #expect(try await folder.text("Notes/1/note.json") == "two")
        #expect(try await folder.text("Notes/2/note.json") == nil)
        #expect(try await folder.files() == ["Notes/1/note.json", "b.json"])
        #expect(try await folder.files(in: "Notes") == ["Notes/1/note.json"])
        #expect(try await folder.files(in: "Nothing") == [])
        #expect(try place.inTrash == [])
    }

    @Test(arguments: ["", "/a", "../a", "a/../../b", "a//b", "a/", "./a", ".git", ".GIT/config", "a/.git/x"])
    func aPathStaysInTheFolder(_ path: String) async throws {
        let place = try Place(), folder = try await place.openPlain(), problem = VersionedFolder.Problem.badPath(path)
        await #expect(throws: problem) { try await folder.write("x", to: path) }
        await #expect(throws: problem) { try await folder.read(path) }
        await #expect(throws: problem) { try await folder.remove(path) }
        await #expect(throws: problem) { try await folder.copy(URL(filePath: "/etc/hosts"), to: path) }
    }

    @Test func aProgramSeesOnlyFiles() async throws {
        let place = try Place(), folder = try await place.openPlain()
        try place.put("x", in: "Notes/.DS_Store")
        try place.put("x", in: "Notes/1/attachments/a.txt")
        try place.put("x", in: "in/.git/config")
        try FileManager.default.createDirectory(at: place.folder.appending(path: "empty"), withIntermediateDirectories: true)
        #expect(try await folder.files() == ["Notes/1/attachments/a.txt"])
    }

    /// The package's own `.git` is a file. When macOS is told to skip a file, it skips the next folder, and which one that is depends on the
    /// names and on the disk.
    @Test func aGitThatIsAFileHidesNoFolder() async throws {
        let place = try Place(), paths = (1...50).map { "Folder \($0)/a" }
        for path in paths + [".git", "Folder 1/.git"] { try place.put("x", in: path) }
        #expect(try await place.openPlain().files() == paths.sorted())
    }

    /// As for the folder itself: its files must not look as if they were gone.
    @Test func aLinkToAFolderCountsAsTheFolder() async throws {
        let place = try Place(), elsewhere = place.root.appending(path: "Elsewhere"), files = FileManager.default
        try files.createDirectory(at: elsewhere.appending(path: "1"), withIntermediateDirectories: true)
        try Data("1".utf8).write(to: elsewhere.appending(path: "1/note.json"))
        try place.put("x", in: "a")
        // The last three would lead around in circles.
        for (link, target) in [("Notes", elsewhere), ("self", place.folder), ("up", place.root), ("../Elsewhere/back", place.folder)] {
            try files.createSymbolicLink(at: place.folder.appending(path: link).standardizedFileURL, withDestinationURL: target)
        }
        let folder = try await place.openPlain()
        #expect(try await folder.files() == ["Notes/1/note.json", "Notes/back", "a", "self", "up"])
        #expect(try await folder.files(in: "Notes") == ["Notes/1/note.json", "Notes/back"])
        #expect(try await folder.text("Notes/1/note.json") == "1")
        await #expect(throws: VersionedFolder.Problem.failed("“Notes” is a folder.")) { try await folder.write("x", to: "Notes") }
        // The disk that it points to isn't there. That doesn't hold up the other files.
        try files.removeItem(at: elsewhere)
        let missing = VersionedFolder.Problem.failed("“note.json”: No such file or directory")
        await #expect(throws: missing) { try await folder.read("Notes/1/note.json") }
        await #expect(throws: missing) { try await folder.write("2", to: "Notes/1/note.json") }
        await #expect(throws: VersionedFolder.Problem.failed("“Notes”: No such file or directory")) { try await folder.files(in: "Notes") }
        #expect(try await folder.files() == ["Notes", "a", "self", "up"])
    }

    @Test func writesReachTheDiskInTheirOrder() async throws {
        let place = try Place(), folder = try await place.openPlain()
        await MainActor.run { (1...200).map { number in Task { try await folder.write("\(number)", to: "a") } } }.asyncForEach { _ = await $0.result }
        #expect(place.text("a") == "200")
    }

    @Test func nothingElseIsLeftInTheFolder() async throws {
        let place = try Place(), folder = try await place.openPlain()
        for number in 1...20 { try await folder.write("\(number)", to: "a") }
        try await folder.copy(place.folder.appending(path: "a"), to: "b")
        try await folder.remove("a")
        #expect(try FileManager.default.subpathsOfDirectory(atPath: place.folder.path) == ["b"])
    }

    @Test func aFolderIsNotReplacedByAFile() async throws {
        let place = try Place(), folder = try await place.openPlain()
        try await folder.write("x", to: "Notes/1/note.json")
        await #expect(throws: VersionedFolder.Problem.failed("“Notes” is a folder.")) { try await folder.write("x", to: "Notes") }
        #expect(place.text("Notes/1/note.json") == "x")
        #expect(try place.inTrash == [])
    }

    // MARK: When it fails

    @Test func aFullDiskKeepsTheOldFile() async throws {
        let disk = try Disk("APFS"), place = try Place(on: disk.url), folder = try await place.openPlain(), large = Data(count: 16_000_000)
        try await folder.write(Data(count: 5_000_000), to: "Notes/a")
        let source = place.root.appending(path: "video.mov")
        try large.write(to: source)
        await #expect(throws: VersionedFolder.Problem.failed("“a”: No space left on device")) { try await folder.write(large, to: "Notes/a") }
        await #expect(throws: VersionedFolder.Problem.failed("“video.mov”: No space left on device")) { try await folder.copy(source, to: "b") }
        #expect(try await folder.read("Notes/a")?.count == 5_000_000)
        #expect(try await folder.files() == ["Notes/a"])
        #expect(try disk.temporaryItems == [])
        await folder.close()
    }

    @Test func aFolderThatCanOnlyBeReadIsRead() async throws {
        let place = try Place(), denied = VersionedFolder.Problem.failed("“a”: Permission denied")
        try place.put("1", in: "Notes/a")
        for path in ["Notes", ""] { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: place.folder.appending(path: path).path) }
        defer { for path in ["", "Notes"] { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place.folder.appending(path: path).path) } }
        let folder = try await place.openPlain()
        #expect(try await folder.text("Notes/a") == "1")
        await #expect(throws: denied) { try await folder.write("2", to: "Notes/a") }
        await #expect(throws: denied) { try await folder.write("2", to: "Notes/2/a") }
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.remove("Notes/a") }
        #expect(place.text("Notes/a") == "1")
    }

    /// A program that gets nothing would start empty, and save over the real data later.
    @Test func whatCanNotBeReachedIsNotGone() async throws {
        let place = try Place(), folder = try await place.openPlain(), note = "Notes/1/note.json", denied = VersionedFolder.Problem.failed("“note.json”: Permission denied")
        try await folder.write("1", to: note)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: place.folder.appending(path: "Notes").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: place.folder.appending(path: "Notes").path) }
        await #expect(throws: denied) { try await folder.read(note) }
        await #expect(throws: denied) { try await folder.url(of: note) }
        await #expect(throws: denied) { try await folder.write("2", to: note) }
        await #expect(throws: denied) { try await folder.remove(note) }
        await #expect(throws: VersionedFolder.Problem.failed("“1”: Permission denied")) { try await folder.files(in: "Notes/1") }
        // A name that is too long for any file is no such case.
        #expect(try await folder.read(String(repeating: "x", count: 300)) == nil)
        #expect(try await folder.files(in: "a/b") == [])
    }

    /// The person locked it, so it stays.
    @Test func aFileThatIsLockedInFinderIsNotChanged() async throws {
        let place = try Place(), folder = try await place.openPlain(), problem = VersionedFolder.Problem.failed("“a”: Operation not permitted")
        try await folder.write("1", to: "a")
        try place.folder.appending(path: "a").lock(true)
        await #expect(throws: problem) { try await folder.write("2", to: "a") }
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.remove("a") }
        #expect(place.text("a") == "1")
        try place.folder.appending(path: "a").lock(false)
        try await folder.write("2", to: "a")
        #expect(place.text("a") == "2")
    }

    // MARK: Copying

    @Test func aCopyHasTheContentAndTheSize() async throws {
        let place = try Place(), folder = try await place.openPlain(), source = place.root.appending(path: "video [1].mov")
        try Data(repeating: 7, count: 300_000).write(to: source)
        #expect(try await folder.copy(source, to: "Notes/1/attachments/video [1].mov") == 300_000)
        #expect(try await folder.read("Notes/1/attachments/video [1].mov") == Data(repeating: 7, count: 300_000))
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func aCopyOfALinkIsWhatItPointsTo() async throws {
        let place = try Place(), folder = try await place.openPlain(), source = place.root.appending(path: "real"), link = place.root.appending(path: "link")
        try Data("real".utf8).write(to: source)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        try await folder.copy(link, to: "a")
        try FileManager.default.removeItem(at: source)
        #expect(place.text("a") == "real")
    }

    @Test func aFileThatIsLockedInFinderCanBeCopied() async throws {
        let place = try Place(), folder = try await place.openPlain(), source = place.root.appending(path: "locked")
        try Data("locked".utf8).write(to: source)
        try source.lock(true)
        defer { try? source.lock(false) }
        try await folder.copy(source, to: "a")
        #expect(place.text("a") == "locked")
        try await folder.write("new", to: "a")
        #expect(place.text("a") == "new")
    }

    @Test func aSlowCopyHoldsUpNobody() async throws {
        let place = try Place(), hasWritten = DispatchSemaphore(value: 0)
        let folder = try await place.openPlain(Tools(copyItem: { _, copy in
            hasWritten.wait()
            try Data("late".utf8).write(to: copy)
        }))
        async let size = folder.copy(URL(filePath: "/etc/hosts"), to: "copy")
        try await folder.write("1", to: "a")
        hasWritten.signal()
        #expect(try await size == 4)
        #expect(place.text("copy") == "late")
    }

    @Test func aCopyThatIsReadyAfterClosingStaysOut() async throws {
        let place = try Place(), isClosed = DispatchSemaphore(value: 0), begun = place.root.appending(path: "begun")
        let folder = try await place.openPlain(Tools(copyItem: { _, copy in
            try Data().write(to: begun)
            isClosed.wait()
            try Data("late".utf8).write(to: copy)
        }))
        let copying = Task { try await folder.copy(URL(filePath: "/etc/hosts"), to: "copy") }
        #expect(try await eventually { FileManager.default.fileExists(atPath: begun.path) })
        await folder.close()
        isClosed.signal()
        await #expect(throws: VersionedFolder.Problem.closed) { try await copying.value }
        #expect(!place.has("copy"))
    }

    @Test func aFolderAndAMissingFileAreNotCopied() async throws {
        let place = try Place(), folder = try await place.openPlain()
        await #expect(throws: VersionedFolder.Problem.failed("“Trash” is a folder.")) { try await folder.copy(place.trash, to: "a") }
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.copy(place.root.appending(path: "nothing"), to: "a") }
        #expect(try await folder.files() == [])
    }

    // MARK: The Trash

    @Test func whatIsRemovedGoesToTheTrashAsOne() async throws {
        let place = try Place(), folder = try await place.openPlain()
        for path in ["a", "1/note.json", "1/attachments/x", "2/note.json"] { try await folder.write("x", to: path) }
        try FileManager.default.createDirectory(at: place.folder.appending(path: "empty"), withIntermediateDirectories: true)
        for path in ["a", "1", "empty", "nothing"] { try await folder.remove(path) }
        #expect(try FileManager.default.subpathsOfDirectory(atPath: place.folder.path).sorted() == ["2", "2/note.json"])
        #expect(try place.inTrash == ["1", "1/attachments", "1/attachments/x", "1/note.json", "a"])
    }

    @Test(arguments: [false, true]) func theFileOfSomeoneElseGoesToTheTrashBeforeItIsReplaced(isRead: Bool) async throws {
        let place = try Place()
        try place.put("before", in: "b")
        let folder = try await place.openPlain()
        try await folder.write("1", to: "a")
        // This one was there when the folder was opened, so the program knows it.
        try await folder.write("1", to: "b")
        #expect(try place.inTrash == [])
        try place.put("by hand", in: "a")
        if isRead { #expect(try await folder.text("a") == "by hand") }
        for text in ["2", "3"] { try await folder.write(text, to: "a") }
        #expect(try place.inTrash == ["a"])
        #expect(try String(contentsOf: place.trash.appending(path: "a"), encoding: .utf8) == "by hand")
        #expect(place.text("a") == "3")
    }

    @Test func aDiskWithoutATrashKeepsTheFileOfSomeoneElse() async throws {
        let place = try Place()
        let folder = try await place.open {
            $0.history = nil
            $0.trash = { _ in throw CocoaError(.featureUnsupported) }
        }
        try await folder.write("1", to: "a.json")
        try place.put("by hand", in: "a.json")
        try await folder.write("2", to: "a.json")
        let files = try await folder.files()
        #expect(files.count == 2 && files[0].hasPrefix("a (replaced 20") && files[0].hasSuffix(").json") && files[1] == "a.json")
        #expect(place.text(files[0]) == "by hand")
        try await folder.remove("a.json")
        #expect(!place.has("a.json"))
    }

    @Test func aTrashThatFailsDeletesNothing() async throws {
        let place = try Place()
        let folder = try await place.open {
            $0.history = nil
            $0.trash = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        }
        try await folder.write("1", to: "a")
        await #expect(throws: VersionedFolder.Problem.self) { try await folder.remove("a") }
        #expect(place.text("a") == "1")
    }
}
