# versioned-folder

A Swift package that controls all reads and writes of one folder, and keeps older versions of it with git. So the people who use your app can see what they had, and go back. The files stay plain files in a plain folder, such as one in Documents or on another disk.

## Requirements

- macOS 14 or later
- Swift 6.2 or later
- git 2.32 or later for the older versions, from the developer tools (`xcode-select --install`) or `brew install git`. Without git, everything else works.

The package runs git through [git-wrapper](https://github.com/rexcosta/git-wrapper), its only dependency.

## What it does

- **One program at a time:** opening locks the folder, and a second program gets `inUse`. macOS gives the lock back when the program ends, also after a crash.
- **No empty folder by mistake:** `open` throws `notFound` when the folder isn't there. Only `create` makes one.
- **Whole files:** a crash leaves the old file or the new one, never half of one.
- **Nothing is replaced unseen:** when someone else changed a file, that gets a version before your app replaces or removes it. When no version can be made, it goes to the Trash.
- **Gone or out of reach:** `read` gives nil only when there is no such file. One that can't be reached, such as behind a link to a disk that isn't there, is an error. So your app never starts empty by mistake.
- **Versions by themselves:** 10 seconds after the last change (`quiet`), at the latest 5 minutes after the first one (`longest`), before something is removed that no version has yet, and when the folder closes. `makeVersion()` makes one at once. Your app gives each its title.
- **A history of its own:** git gets none of the person's settings: no hooks, no signing, no list of files to ignore, and no email address.
- **Only what belongs there:** files over 100 MB (`largestFile`), files that can't be read, another repository in the folder, and what macOS writes, such as `.DS_Store`, are in no version.
- **The Trash for the rest:** what your app removes and no version has goes to the Trash. When that is one file of a folder, the whole folder goes there, so that it can be put back as one.
- **Going back is a step forward:** `goBack` first makes a version of what is there, and then one of what came back. So the person can go forward again.
- **All of it or nothing:** when `goBack` can't bring back every file, such as on a full disk, the folder stays as it was.
- **git never stops a write:** without git, or when git fails, the files are saved all the same. `historyProblem` says why there is no version, and the next change tries again.
- **Large files have a folder of their own:** your app says from which size on, for each file that it copies. It reads, lists and removes them like all others.
- **Branches:** `branches` lists those of the history, and `versions(on:)` what is on one. The package makes its versions on the branch in use. It makes, switches and merges none.

## Example

```swift
import Foundation
import VersionedFolder

let documents = URL.documentsDirectory.appending(path: "My App")
let history = URL.applicationSupportDirectory.appending(path: "My App/History/1.git")

var settings = VersionedFolder.Settings(history: history, author: "My App") { cause, changes in
    let names = changes.map(\.path).joined(separator: ", ")
    return switch cause {
    case .first: "The first version"
    case .saved: "Changed: \(names)"
    case .found: "Changed outside of My App: \(names)"
    case .wentBack(let date): "Back to \(date.formatted())"
    }
}
settings.largeFiles = documents.appending(path: "Large Files")

// `create` makes the folder when it isn't there. Use it once, and `open` from then on.
let folder = try await VersionedFolder.create(documents.appending(path: "Data"), settings: settings)

try await folder.write(Data("Buy milk".utf8), to: "Notes/1/note.txt")
let note = try await folder.read("Notes/1/note.txt")  // nil when there is no such file

// Over 50 MB, it goes to the folder for large files. Your app sees no difference.
let video = URL.moviesDirectory.appending(path: "video.mov")
try await folder.copy(video, to: "Notes/1/video.mov", largeOver: 50_000_000)
let paths = try await folder.files(in: "Notes/1")  // "Notes/1/note.txt" and "Notes/1/video.mov"
let place = try await folder.url(of: "Notes/1/video.mov")  // to open it in another app

// A version comes by itself after 10 seconds. This one comes now.
await folder.makeVersion()
if let problem = await folder.historyProblem { print("No version: \(problem)") }

try await folder.remove("Notes/1")
let versions = try await folder.versions()  // the newest first
try await folder.goBack(to: versions[0])  // the note is there again, with its video

for branch in try await folder.branches() { print(branch.name, branch.latest.title) }

await folder.close()
```

Each call throws a `VersionedFolder.Problem`, as a typed throw. Its `failed` has words for people.

## What goes where

```
~/Documents/My App/Data/
  Notes/1/note.txt
  Notes/1/video.mov (large file).txt     a line of text: "video 3F09A1.mov"
  .git                                   a line of text: where the history is
~/Documents/My App/Large Files/
  video 3F09A1.mov
~/Library/Application Support/My App/History/1.git
```

- **The history is outside the folder.** Keep it out of iCloud Drive too: iCloud syncs one file at a time, and that can break a repository.
- **The `.git`** lets the person use git in the folder, such as `git log`, or `git switch --create` for a branch. The package leaves a `.git` alone that it didn't make. In a folder that is part of another repository, it makes none.
- **A large file** has a name of its own in its folder, because two can have the same one. git keeps the line of text, and the file stays. So it is there again when the person goes back. Never give one folder for large files to two folders.

## Good to know

- A removed file stays in the older versions, and so does a password that someone saved by mistake. Only `deleteOlderVersions()` takes them away, on every branch.
- Of a large file, there are no older versions: when someone changes it, no version has what it was before. A removed one takes up space until `deleteOlderVersions()`, which puts those that nobody needs anymore in the Trash.
- When the person goes back, a file that no version has can be in the way. It goes to the Trash as "video (replaced 2026-12-29 180203).mov".
- Some older disk formats, such as HFS+, keep the time of a file only in whole seconds. There, your app doesn't see a change by someone else in the same second and with the same size, and replaces it.
- Some disks have no Trash, such as one in the network. What your app removes is deleted there, also when no version has it.
- The person can move a folder in the folder to another place, and leave a link. Your app reads and writes the files there as before. But no version has them, because git keeps only where a link leads.
- Each call is whole by itself. Between two calls, another task of your app can write to the folder.
- The first access to a folder such as Documents can wait until the person has answered macOS's question. That holds up none of Swift's threads.
- It wasn't tried in iCloud Drive, on a network disk, or in an app with the App Sandbox.

## Use it in a project

Add the package to your `Package.swift`:

```swift
dependencies: [.package(url: "https://github.com/rexcosta/versioned-folder", from: "1.0.0")],
targets: [
    .target(name: "YourTarget", dependencies: [.product(name: "VersionedFolder", package: "versioned-folder")]),
]
```

For a copy on your Mac, use `.package(path: "../versioned-folder")`.

## Tests

```sh
swift test
```

If they don't compile because `TestingMacros` isn't found, put `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` in front of `swift test`: the Command Line Tools alone can't build them. The tests run the real git, in temporary folders and on small disk images. They never touch your Trash, your Documents or your git settings.
