import Foundation
import Testing

@testable import VersionedFolder

@Suite struct GitTests {
    // MARK: The person's git

    @Test func gitGetsNoneOfThePersonsSettings() async throws {
        let place = try Place(), home = place.root.appending(path: "Home"), hooks = home.appending(path: "hooks")
        try FileManager.default.createDirectory(at: home.appending(path: ".config/git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
        try Data("*.log\n".utf8).write(to: home.appending(path: ".config/git/ignore"))
        try Data("*.log text eol=lf filter=missing\n".utf8).write(to: home.appending(path: ".config/git/attributes"))
        try Data("""
            [user]
            name = Somebody
            email = somebody@example.com
            [core]
            hooksPath = \(hooks.path)
            autocrlf = input
            [commit]
            gpgSign = true
            [gpg]
            program = /usr/bin/false
            """.utf8).write(to: home.appending(path: ".gitconfig"))
        for hook in ["pre-commit", "post-commit"] {
            let file = hooks.appending(path: hook)
            try Data("#!/bin/sh\ntouch '\(place.root.path)/hook ran'\n".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let environment = ["HOME": home.path, "XDG_CONFIG_HOME": home.appending(path: ".config").path]

        // The settings do something: this is what plain git makes of the same files.
        let plain = place.root.appending(path: "Plain")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        try Data().write(to: plain.appending(path: "a.log"))
        try shell("/bin/sh", ["-c", "cd '\(plain.path)' && git init -q && git add . && test -z \"$(git ls-files)\" && ! git commit -q --allow-empty -m x"], environment)
        #expect(FileManager.default.fileExists(atPath: place.root.appending(path: "hook ran").path))
        try FileManager.default.removeItem(at: place.root.appending(path: "hook ran"))

        // Even when git finds the person's home by itself.
        let seen = place.root.appending(path: "environment")
        let git = try place.standIn("env > '\(seen.path)'; export HOME='\(home.path)' XDG_CONFIG_HOME='\(home.path)/.config'")
        let folder = try await place.open(Tools(git: git))
        try await folder.write("1\r\n", to: "a.log")
        await folder.makeVersion()
        #expect(await folder.historyProblem == nil)
        #expect(try await folder.titles == ["first: +a.log"])
        #expect(try place.kept("a.log") == "1\r\n")
        #expect(try place.git("log", "--format=%an %ae %cn %ce %G?") == "Tester nobody@localhost Tester nobody@localhost N\n")
        #expect(!FileManager.default.fileExists(atPath: place.root.appending(path: "hook ran").path))
        let names = try String(contentsOf: seen, encoding: .utf8).split(separator: "\n").map { $0.prefix { $0 != "=" } }
        // The shell of the stand-in adds the last three.
        #expect(Set(names).isSubset(of: [
            "PATH", "LC_ALL", "GIT_CONFIG_GLOBAL", "GIT_CONFIG_NOSYSTEM", "GIT_DIR", "GIT_OPTIONAL_LOCKS", "GIT_TERMINAL_PROMPT", "PWD", "SHLVL", "_",
        ]))
    }

    @Test func thePersonCanUseGitInTheFolder() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        #expect(place.text(".git") == "gitdir: \(place.history.path)\n")
        #expect(try place.gitInTheFolder("log", "--format=%s") == "first: +a\n")
        #expect(try place.gitInTheFolder("status", "--porcelain") == "")
        #expect(try await folder.files() == ["a"])
        // It came from another Mac, where the history is somewhere else.
        try place.put("gitdir: /Users/other/History/1234.git\n", in: ".git")
        await folder.makeVersion()
        #expect(place.text(".git") == "gitdir: \(place.history.path)\n")
    }

    @Test func theRepositoryOfThePersonStaysAsItIs() async throws {
        let place = try Place()
        // The folder is in a repository.
        try shell("/usr/bin/git", ["init", "-q", place.root.path])
        let folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        #expect(try await folder.titles == ["first: +a"])
        #expect(!place.has(".git"))
        // The person made one in the folder itself, or points to another one.
        try shell("/usr/bin/git", ["init", "-q", place.folder.path])
        let config = place.text(".git/config")
        try await folder.write("2", to: "a")
        await folder.makeVersion()
        #expect(place.text(".git/config") == config && config != nil)
        try FileManager.default.removeItem(at: place.folder.appending(path: ".git"))
        try place.put("gitdir: /somewhere/else\n", in: ".git")
        try await folder.write("3", to: "a")
        await folder.makeVersion()
        #expect(place.text(".git") == "gitdir: /somewhere/else\n")
        #expect(try await folder.titles == ["saved: ~a", "saved: ~a", "first: +a"])
    }

    @Test func hooksInTheHistoryDoNotRun() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        // Some tools put theirs into the repository of the folder where they are started.
        let hook = place.history.appending(path: "hooks/prepare-commit-msg")
        try FileManager.default.createDirectory(at: hook.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try await folder.write("2", to: "a")
        await folder.makeVersion()
        #expect(await folder.historyProblem == nil)
        #expect(try await folder.versions().count == 2)
    }

    // MARK: When git doesn't work

    @Test func withoutGitTheFilesAreSavedAllTheSame() async throws {
        let place = try Place(), git = place.root.appending(path: "git"), clock = TestClock()
        let folder = try await place.open(clock, git: git)
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        #expect(await folder.historyProblem == .gitMissing)
        await #expect(throws: VersionedFolder.Problem.history(.gitMissing)) { try await folder.versions() }
        #expect(place.text("a") == "1")
        // It tries again by itself, also when nothing else changes. After the first time, it waits for the next one.
        clock.move(by: .seconds(10))
        #expect(try await eventually { clock.isWaitedFor })
        try FileManager.default.moveItem(at: place.standIn(""), to: git)
        #expect(try await eventually {
            clock.move(by: .seconds(300))
            return try await folder.titles == ["first: +a"]
        })
        #expect(await folder.historyProblem == nil)
    }

    @Test(arguments: ["git version 2.31.9", "git version 1.9 (Apple Git-50)"]) func anOldGitIsAProblem(_ version: String) async throws {
        let place = try Place(), git = try place.standIn("echo '\(version)'; exit 0")
        let folder = try await place.open(Tools(git: git))
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        let problem = VersionedFolder.HistoryProblem.gitTooOld(String(version.split(separator: " ")[2]))
        #expect(await folder.historyProblem == problem)
        // It is still too old the second time.
        await #expect(throws: VersionedFolder.Problem.history(problem)) { try await folder.versions() }
        #expect(place.text("a") == "1")
        #expect(!FileManager.default.fileExists(atPath: place.history.path))
    }

    @Test func aFailureOfGitIsToldInItsWords() async throws {
        let place = try Place(), fails = place.root.appending(path: "fails")
        let git = try place.standIn("case \"$*\" in *commit*) if [ -e '\(fails.path)' ]; then printf 'warning: x\\nfatal: the disk is full\\n' >&2; exit 128; fi;; esac")
        let folder = try await place.open(Tools(git: git))
        try Data().write(to: fails)
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        #expect(await folder.historyProblem == .failed("the disk is full"))
        #expect(place.text("a") == "1")
        try FileManager.default.removeItem(at: fails)
        await folder.makeVersion()
        #expect(await folder.historyProblem == nil)
        #expect(try await folder.titles == ["first: +a"])
    }

    /// A copy of the folder has the same history, such as a copy of the real data for a test.
    @Test func twoCopiesOfAFolderDoNotUseTheHistoryTogether() async throws {
        let place = try Place(), folder = try await place.open(), copy = place.root.appending(path: "Copy")
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try FileManager.default.copyItem(at: place.folder, to: copy)
        let other = try await VersionedFolder.open(copy, settings: place.settings)
        try await other.write("2", to: "a")
        await other.makeVersion()
        #expect(await other.historyProblem == .inUse)
        #expect(try await folder.titles == ["first: +a"])
        await folder.close()
        await other.makeVersion()
        #expect(await other.historyProblem == nil)
        #expect(try await other.titles == ["saved: ~a", "first: +a"])
    }

    @Test(arguments: Place.partsOfAHistory) func aDamagedHistoryIsNoEmptyOne(_ part: String) async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try place.damage(part)
        try await folder.write("2", to: "a")
        await folder.makeVersion()
        #expect(place.text("a") == "2")
        guard case .failed = await folder.historyProblem else { Issue.record("no problem was told"); return }
        // Without its index, git can still list them.
        #expect((try? await folder.versions()) != [])
    }

    /// The name of a branch is a small file, or a line in another one after git has cleaned up. Without it, git says that there are no commits yet.
    @Test(arguments: ["refs/heads/main", "refs/heads", "packed-refs"]) func aLostBranchIsNoEmptyHistory(_ part: String) async throws {
        let place = try Place(), folder = try await place.open(), problem = VersionedFolder.HistoryProblem.failed("The history is damaged.")
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        if part == "packed-refs" { try place.git("pack-refs", "--all") }
        try FileManager.default.removeItem(at: place.history.appending(path: part))
        await #expect(throws: VersionedFolder.Problem.history(problem)) { try await folder.versions() }
        await #expect(throws: VersionedFolder.Problem.history(problem)) { try await folder.branches() }
        try await folder.write("2", to: "a")
        await folder.makeVersion()
        #expect(await folder.historyProblem == problem)
        try await folder.deleteOlderVersions()
        #expect(try await folder.titles == ["first: +a"])
    }

    /// The person made it with git. It isn't lost: it never had one.
    @Test func aBranchWithoutCommitsIsEmpty() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        try place.gitInTheFolder("switch", "--quiet", "--orphan", "new")
        #expect(try await folder.versions() == [])
        #expect(try await folder.branches().map(\.isCurrent) == [false])
        try await folder.write("1", to: "b")
        await folder.makeVersion()
        #expect(try await folder.titles == ["first: +b"])
        #expect(try await folder.branches().map(\.name) == ["main", "new"])
    }

    /// Without being told where the repository is, git looks for one in the folders above.
    @Test func aDamagedHistoryDoesNotShowTheCommitsOfAnotherRepository() async throws {
        let place = try Place()
        try shell("/usr/bin/git", ["init", "-q", place.root.path])
        try shell("/usr/bin/git", ["-C", place.root.path, "-c", "user.name=x", "-c", "user.email=x@localhost", "commit", "-q", "--allow-empty", "-m", "not ours"])
        let folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        #expect(try await folder.titles == ["first: +a"])
        try place.damage("HEAD")
        let problem = VersionedFolder.Problem.history(.failed("The history is damaged."))
        await #expect(throws: problem) { try await folder.versions() }
        await #expect(throws: problem) { try await folder.branches() }
    }

    @Test func aGitThatHangsIsEnded() async throws {
        let place = try Place(), git = try place.standIn("case \"$*\" in *diff-files*) exec sleep 30;; esac")
        let folder = try await place.open(Tools(git: git, timeout: 1))
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        #expect(await folder.historyProblem == .failed("git took too long"))
        #expect(place.text("a") == "1")
    }

    @Test func whatACrashLeftOfAHistoryIsNoProblem() async throws {
        let place = try Place()
        for name in ["1234.git.new", "1234.git.old"] {
            try FileManager.default.createDirectory(at: place.root.appending(path: "History/\(name)/objects"), withIntermediateDirectories: true)
        }
        let folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        #expect(try await folder.titles == ["first: +a"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.root.appending(path: "History").path) == ["1234.git"])
    }

    @Test func aLockThatACrashLeftIsRemoved() async throws {
        let place = try Place(), folder = try await place.open()
        try await folder.write("1", to: "a")
        await folder.makeVersion()
        for (number, name) in ["index.lock", "HEAD.lock", "refs/heads/main.lock"].enumerated() {
            let lock = place.history.appending(path: name)
            try Data().write(to: lock)
            try await folder.write("new \(number)", to: "a")
            await folder.makeVersion()
            // Somebody may be at work: the person can use git in the folder too.
            guard case .failed(let words) = await folder.historyProblem else { Issue.record("no problem with a new \(name)"); continue }
            #expect(words.contains(name))
            try FileManager.default.setAttributes([.modificationDate: Date.now - 90], ofItemAtPath: lock.path)
            await folder.makeVersion()
            #expect(await folder.historyProblem == nil)
            #expect(try place.kept("a") == "new \(number)")
        }
    }

    // MARK: While git works

    @Test func nothingIsWrittenWhileGitReads() async throws {
        let place = try Place(), log = place.root.appending(path: "log")
        let git = try place.standIn("cd \"$2\"; case \"$*\" in *update-index*) cat a >> '\(log.path)'; sleep 0.5; cat a >> '\(log.path)';; esac")
        let folder = try await place.open(Tools(git: git))
        try await folder.write("1", to: "a")
        try await folder.write("2", to: "a")
        async let version: Void = folder.makeVersion()
        #expect(try await eventually { FileManager.default.fileExists(atPath: log.path) })
        try await folder.write("3", to: "a")
        await version
        #expect(try String(contentsOf: log, encoding: .utf8) == "22")
        #expect(place.text("a") == "3")
    }
}
