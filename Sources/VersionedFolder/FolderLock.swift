import Foundation

/// Keeps other programs that use this package out of a folder. macOS gives the lock back when this object goes, and when the program ends.
final class FolderLock: Sendable {
    private let descriptor: Int32

    init(_ folder: URL) throws(VersionedFolder.Problem) {
        // O_CLOEXEC: a program that this one starts would keep the lock.
        let descriptor = open(folder.path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw .init(opening: errno) }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            // Some network disks have no locks. Nobody can be kept out there.
            guard code == ENOTSUP || code == EOPNOTSUPP else {
                close(descriptor)
                throw code == EWOULDBLOCK ? .inUse : .init(opening: code)
            }
        }
        self.descriptor = descriptor
    }

    deinit {
        // A program that is just being started has a copy of the descriptor for a moment, and closing this one wouldn't be enough.
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    /// False when the folder was moved or deleted, when its disk went away, or when another folder is in its place.
    func isStill(at folder: URL) -> Bool {
        var mine = stat(), there = stat()
        return fstat(descriptor, &mine) == 0 && stat(folder.path(percentEncoded: false), &there) == 0
            && mine.st_ino == there.st_ino && mine.st_dev == there.st_dev
    }
}
