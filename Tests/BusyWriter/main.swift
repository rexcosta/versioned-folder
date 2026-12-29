import Foundation
import VersionedFolder

// Works without a pause until a test kills it, or until that test is gone.
let folder = URL(filePath: CommandLine.arguments[1]), history = URL(filePath: CommandLine.arguments[2])
let source = URL(filePath: CommandLine.arguments[4])
var settings = VersionedFolder.Settings(history: history, author: "Busy") { _, _ in "Busy" }
settings.largeFiles = URL(filePath: CommandLine.arguments[3])

if CommandLine.arguments.contains("goes back") {
    // Back and forth between two versions of 40 files.
    let opened = try await VersionedFolder.create(folder, settings: settings)
    for text in ["1", "2"] {
        for number in 1...40 { try Data(String(repeating: text, count: 5_000).utf8).write(to: folder.appending(path: "\(number)")) }
        await opened.makeVersion()
    }
    while getppid() != 1 { try await opened.goBack(to: opened.versions()[1]) }
    exit(0)
}

// The same number 20,000 times in two files, then the next number, with a version all the time. The second file is large each other time.
(settings.quiet, settings.longest) = (.milliseconds(5), .milliseconds(20))
let opened = try await VersionedFolder.create(folder, settings: settings)
for number in 1... {
    if getppid() == 1 { break }
    let text = Data(String(repeating: "\(number)\n", count: 20_000).utf8)
    try await opened.write(text, to: "numbers.txt")
    try text.write(to: source)
    try await opened.copy(source, to: "copies.txt", largeOver: number % 2 == 0 ? 0 : .max)
    guard number == 3 else { continue }
    // A program that this one starts, and that outlives it. Foundation's Process would close everything for it.
    var child: pid_t = 0
    let arguments = [strdup("sleep"), strdup("60"), nil]
    posix_spawn(&child, "/bin/sleep", nil, nil, arguments, nil)
    FileHandle.standardOutput.write(Data("\(child)".utf8))
}
