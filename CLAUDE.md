# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Commands

Use Xcode's toolchain for every build and test. `xcode-select` points at the Command Line Tools, where SwiftPM can't find Swift Testing's `TestingMacros` plugin, so the test target doesn't compile there. That failure is not a code bug.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build --build-tests                                    # everything, tests included
swift test                                                   # all tests, about 10 seconds
swift test --filter GoingBackTests                           # one suite
swift test --filter 'GoingBackTests/everyByteComesBack'      # one test
```

## Architecture

A Swift package for macOS 14+, in Swift 6 language mode, with typed throws. It has one product and module, `VersionedFolder`, and one dependency, `git-wrapper`, which runs git.

- **`VersionedFolder.swift`:** the public actor, with all calls. Each runs from its start to its end on the queue of the folder. It remembers what each file was like when it was seen last (`seen`), what waits for a version (`waiting`), what of that is someone else's (`foreign`), and what the newest version doesn't have (`leftOut`). Only `copy` isn't on the queue while it copies, so other calls go on meanwhile.
- **`History.swift`:** the older versions. It makes the repository, asks git what changed, gives it the exact list of files to read, and makes the commit. `waitForGit` holds the queue until git has answered.
- **`LargeFiles.swift`:** the second folder, and the lines of text that stand for its files.
- **`Moves.swift`:** the steps of going back, each with its way back.
- **`FolderLock.swift`:** the lock on a folder or a history (`flock`), and whether the folder is still the one that was opened.
- **`Stamp.swift`:** what tells whether a file is still the one that was seen, and whether it is gone or only out of reach. Also which files macOS writes by itself.
- **`Settings.swift`** has the settings and the public models, and `Tools`, which tests change. **`Problem.swift`** has the errors.

### What the code relies on

- **What git gets** is in `History.git(for:)` and `History.run`, and nowhere else. The environment has nothing of the person's. Without `GIT_DIR`, git looks for a repository in the folders above when the history is damaged, and then answers from another one.
- **The names of files** come from git, and go back to it through standard input, separated by NUL. So no name is an option or a pattern.
- **A file gets its place in one step:** it is made in a folder of macOS for this on the same disk, brought to the disk with a barrier, and then renamed. What is removed is first moved out of the folder in one step.
- **A line next to its file means nothing.** The order is: the large file, its line, and then the small file goes that was there. So a crash leaves the old file or the new one here too.
- **A large file only leaves its folder** when no version can need it: when there is no repository, or after `deleteOlderVersions` has deleted it.
- **git's index is what the newest version has,** also of a file that has grown too large since. So `leftOut` is asked too.
- **Out of reach is not gone.** `Stamp` throws then, and `try?` is only for places where a wrong answer costs nothing.
- **Going back is an exchange.** git writes the older files to another place on the same disk, with an index of its own. Then `exchange` renames them into their places. Until all of it has worked, nothing is deleted, and what no version has is still in the folder under another name. git's own `restore` stops halfway on a full disk, and leaves a locked file without an error.
- **A link to a folder counts as the folder** for `files`, `read` and `write`. For git, `remove` and going back, it is a file that says where it leads. So `paths(below:)` has two lists.

## Rules

- No `await` in a method that runs on the queue: another call would get in there, in the middle of a change or while git reads.
- Only the queue of a folder calls `waitForGit`. On one of Swift's own threads, it can hang.
- Nothing is replaced or removed before a version has it, or the Trash. Before you add a way to change the folder, look at `replace`, `takeAway` and `exchange`.
- git never stops a write. A problem with the history goes into `historyProblem`.
- The package is for any app: it doesn't know or name one. It has no other dependency.
- A new promise needs a test, and a fix needs a test that failed before it.
- Keep `README.md` in step with changes to public behavior.
- Doc comments and the README use short, plain sentences that say what a thing does and why. Write new ones the same way.

## Tests

Swift Testing (`@Suite`, `@Test`, `#expect`), not XCTest. They run the real git, in temporary folders. They never touch the real Trash, Documents or the person's git settings.

- **`Place`** is a folder with its large files, its history and a Trash of its own, which go away with the test. No version comes by itself there: a test calls `makeVersion()`, or opens with a `TestClock`.
- **`Disk`** is a small disk image, for other file systems, a full disk, and one that can only be read.
- **`standIn`** makes a git that fails or waits where a test says so, and does all else with the real one.
- **`busy-writer`** (`Tests/BusyWriter`) is a program that writes, or goes back and forth, without a pause. `CrashTests` kills it.

## Docs

Designs and plans go in `docs/superpowers/`. That folder and `.superpowers/` are local: `.gitignore` keeps them out of the repository.

## PRs

- Do not use `git push` for the `main` branch. Make each change in a branch, and send the branch as a PR.
- Before you make a PR, use the `pr-description` agent. Tell the agent which checks you did.
- Show the title and the body from the agent to the user before you make the PR.
- Do not merge a PR. The user merges the PRs.
