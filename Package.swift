// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "versioned-folder",
    platforms: [.macOS(.v14)],
    products: [.library(name: "VersionedFolder", targets: ["VersionedFolder"])],
    dependencies: [.package(url: "https://github.com/rexcosta/git-wrapper", from: "1.0.0")],
    targets: [
        .target(name: "VersionedFolder", dependencies: [.product(name: "GitClient", package: "git-wrapper")]),
        // A test starts it, and kills it while it works.
        .executableTarget(name: "busy-writer", dependencies: ["VersionedFolder"], path: "Tests/BusyWriter"),
        .testTarget(name: "VersionedFolderTests", dependencies: ["VersionedFolder", "busy-writer"]),
    ]
)
