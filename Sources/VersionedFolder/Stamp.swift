import Foundation

/// What macOS writes next to the files of people: how a folder looks in Finder, and the tags of a file on a disk that can't keep them.
func isOfMacOS(_ name: String) -> Bool { name == ".DS_Store" || name.hasPrefix("._") }

/// What tells whether a file is still the one that was seen.
struct Stamp: Equatable, Sendable {
    let size: Int64
    let isFolder: Bool
    let isLink: Bool
    private let disk: dev_t
    private let node: UInt64
    private let seconds: Int
    private let nanoseconds: Int

    /// Nil when there is neither a file nor a folder. One that can't be reached is an error, because it must not look as if it were gone.
    init?(_ item: URL, followsLink: Bool = false) throws {
        let (info, problem) = Self.look(at: item, followsLink: followsLink)
        if problem != 0 {
            // A name that is too long is the name of no file.
            guard [ENOENT, ENOTDIR, ENAMETOOLONG].contains(problem) else { throw POSIXError(.init(rawValue: problem) ?? .EIO) }
            // Is it behind a link to a disk that isn't there?
            var above = item
            while above.path != "/", Self.look(at: above, followsLink: false).problem != 0 { above.deleteLastPathComponent() }
            if Self.look(at: above, followsLink: true).problem != 0 { throw POSIXError(.ENOENT) }
            return nil
        }
        size = info.st_size
        (isFolder, isLink) = (info.st_mode & S_IFMT == S_IFDIR, info.st_mode & S_IFMT == S_IFLNK)
        (disk, node) = (info.st_dev, info.st_ino)
        (seconds, nanoseconds) = (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
    }

    func isSameItem(as other: Stamp) -> Bool { (disk, node) == (other.disk, other.node) }

    private static func look(at item: URL, followsLink: Bool) -> (info: stat, problem: Int32) {
        var info = stat()
        // Not `path(percentEncoded:)`: the slash at the end of a folder's path would follow a link.
        let result = fstatat(AT_FDCWD, item.path, &info, followsLink ? 0 : AT_SYMLINK_NOFOLLOW)
        return (info, result == 0 ? 0 : errno)
    }
}
