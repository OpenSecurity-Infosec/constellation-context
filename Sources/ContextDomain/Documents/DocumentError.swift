import Foundation

/// Why a file could not be opened or handed to an AI. Never carries a path
/// or any of the file's text, so it is safe to log.
public enum DocumentError: Error, Equatable, Sendable {
    case notFound
    case unreadable
    case symlink
    case folder
    /// A pipe, socket or device.
    case notAFile
    case tooLarge(limit: Int)
    /// Another app wrote to the file while it was being read. Try again.
    case changedWhileReading
    /// It looked like text at the start but is not text all the way through.
    case notText
    /// The file is no longer the version the person marked.
    case changedSinceMarked
    /// The file is the same, but a marked passage can't be found in it.
    case markedPassageMissing
    /// A marked passage has no known area, so it can't be painted over.
    case cannotCoverPicture
    /// A reader broke the contract: a repeated or badly formed passage
    /// id, or an area that isn't on the page.
    case invalidPassages

    public var message: String {
        switch self {
        case .notFound: "That file no longer exists."
        case .unreadable: "Context can't read this file. Check its permissions."
        case .symlink: "This is a link to another file. Open the original."
        case .folder: "This is a folder, not a file."
        case .notAFile: "This isn't an ordinary file."
        case .tooLarge(let limit): "This file is too large to read here. The limit is \(limit / 1_048_576) MB."
        case .changedWhileReading: "This file changed while Context was reading it. Try again."
        case .notText: "This file isn't readable as text."
        case .changedSinceMarked: "This file changed since you marked it."
        case .markedPassageMissing: "Context can't find a part you left out. Mark this file again."
        case .cannotCoverPicture: "A part you left out can't be covered on the picture, so only the words can be shared."
        case .invalidPassages: "Context couldn't split this file into parts."
        }
    }
}
