import Foundation

extension VersionedFolder {
    /// What the program wants from its folder.
    public struct Settings: Sendable {
        /// The git repository with the older versions, such as `…/History/1234.git`. It is made when it isn't there. Keep it outside
        /// the folder, and outside iCloud Drive, which can break it. Nil: there are no versions.
        public var history: URL?
        /// The folder for large files, such as `…/Large Files`: see `copy`. It is made when the first one comes. Keep it outside the
        /// folder, and never give it to two folders. Nil: large files are in the folder, like all others.
        public var largeFiles: URL?
        /// Who makes the versions: the name of the program.
        public var author: String
        /// What a version is called, in one line.
        public var title: @Sendable (Cause, [Change]) -> String
        /// A version is made when nothing was changed for this long. So it never has only half of a change.
        public var quiet: Duration = .seconds(10)
        /// A change waits this long at most, while others follow it.
        public var longest: Duration = .seconds(300)
        /// Larger files stay out of the versions. In bytes. `copy` puts them in the folder for large files, if there is one.
        public var largestFile: Int64 = 100_000_000
        /// Where a file goes that no version has. For tests, which must not fill the real Trash.
        public var trash: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

        public init(history: URL?, author: String, title: @escaping @Sendable (Cause, [Change]) -> String) {
            self.history = history
            self.author = author
            self.title = title
        }
    }

    /// Why a version was made.
    public enum Cause: Hashable, Sendable {
        /// The history begins with everything that is in the folder.
        case first
        /// The program changed something.
        case saved
        /// Someone else changed something, or the program ended before it could make a version.
        case found
        /// The folder went back to the version of this moment.
        case wentBack(Date)
    }

    /// What happened to a file between two versions.
    public struct Change: Hashable, Sendable {
        public enum Kind: Hashable, Sendable { case added, changed, removed }
        public var path: String
        public var kind: Kind

        public init(path: String, kind: Kind) {
            self.path = path
            self.kind = kind
        }
    }

    /// A line of versions. This package makes one, `main`, with the first version. The person can make others with git.
    public struct Branch: Hashable, Identifiable, Sendable {
        /// Its full name, such as "refs/heads/main".
        public var id: String
        public var name: String
        /// Whether the next version goes there.
        public var isCurrent: Bool
        public var latest: Version

        public init(id: String, name: String, isCurrent: Bool, latest: Version) {
            self.id = id
            self.name = name
            self.isCurrent = isCurrent
            self.latest = latest
        }
    }

    /// The whole folder, as it was at a moment.
    public struct Version: Hashable, Identifiable, Sendable {
        /// The commit.
        public var id: String
        public var date: Date
        public var title: String

        public init(id: String, date: Date, title: String) {
            self.id = id
            self.date = date
            self.title = title
        }
    }
}

/// What the tests change.
struct Tools: Sendable {
    /// Another git than the one on this Mac.
    var git: URL?
    var copyItem: @Sendable (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    var now: @Sendable () -> ContinuousClock.Instant = { .now }
    var sleep: @Sendable (ContinuousClock.Instant) async -> Void = { try? await Task.sleep(until: $0, clock: .continuous) }
    /// How long one run of git may take, in seconds. When it reads files, it gets one more for each megabyte.
    var timeout: TimeInterval = 600
    /// A lock of git that is older was left by a crash. In seconds.
    var oldestLock: TimeInterval = 60
}
