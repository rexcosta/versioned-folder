import Foundation

extension VersionedFolder {
    /// Why the folder can't be opened, or a file in it can't be read or saved.
    public enum Problem: Error, Equatable, Sendable {
        /// There is no folder: it was moved or deleted, or its disk isn't there.
        case notFound
        /// macOS, or the rights of the folder, keep the program out.
        case noAccess
        /// Another program has the folder open.
        case inUse
        /// The program closed the folder.
        case closed
        /// The path leaves the folder, or is git's own.
        case badPath(String)
        /// The older versions can't be read or brought back.
        case history(HistoryProblem)
        /// Anything else, in words for people.
        case failed(String)
    }

    /// Why no version could be made. The files are saved all the same.
    public enum HistoryProblem: Error, Equatable, Sendable {
        /// Another program uses these older versions: it has a copy of the folder open.
        case inUse
        case gitMissing
        /// The version of git that is there. 2.32 is needed.
        case gitTooOld(String)
        /// Anything else, in git's words.
        case failed(String)
    }
}

extension VersionedFolder.Problem {
    init(_ error: any Error) { self = error as? Self ?? .failed(error.localizedDescription) }

    /// macOS would name the temporary place where a file is made. People know it by its own name.
    init(_ error: any Error, about path: String) {
        let code = (error as? POSIXError ?? (error as NSError).underlyingErrors.lazy.compactMap { $0 as? POSIXError }.first)?.code
        let reason = code.map { String(cString: strerror($0.rawValue)) } ?? error.localizedDescription
        self = error as? Self ?? .failed("“\(URL(filePath: path).lastPathComponent)”: \(reason)")
    }

    /// For the folder itself.
    init(opening error: any Error) {
        switch (error as? CocoaError)?.code {
        case .fileReadNoPermission, .fileWriteNoPermission: self = .noAccess
        case .fileReadNoSuchFile, .fileNoSuchFile: self = .notFound
        default: self.init(error)
        }
    }

    init(opening code: Int32) {
        self = switch code {
        case ENOENT, ENOTDIR: .notFound
        // macOS answers EPERM when it keeps a program out of Documents.
        case EACCES, EPERM: .noAccess
        default: .failed(String(cString: strerror(code)))
        }
    }
}
