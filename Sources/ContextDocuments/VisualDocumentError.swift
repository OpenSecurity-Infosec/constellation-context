import Foundation

/// Why a PDF or picture could not be read. Carries no path and no text from
/// the file. The raw value travels from the helper to the app.
public enum VisualDocumentError: String, Error, Codable, Sendable {
    /// A password-protected PDF. Never an empty document in disguise.
    case lockedPDF
    /// The bytes are not a readable PDF or image.
    case damaged
    /// A readable container with nothing in it (a zero-page PDF).
    case empty
    /// Declared pixel dimensions are beyond what may be decoded.
    case imageTooLarge
    case tooManyPages
    case noSuchPage
    case tookTooLong
    case tooMuchMemory
    /// macOS hasn't prepared text recognition for the helper yet.
    case visionNotReady
    /// It works, but not on this picture.
    case visionFailed
    /// The app was moved or changed and its helper is not where it belongs.
    case helperMissing
    /// The helper stopped, or its answer made no sense.
    case helperFailed

    public var message: String {
        switch self {
        case .lockedPDF: "This PDF is locked. Unlock it first."
        case .damaged: "Context can't read this file. It may be damaged."
        case .empty: "This file has no pages."
        case .imageTooLarge: "This image is too large to read here."
        case .tooManyPages: "This PDF is too long to read here. The limit is \(PDFReader.maxPages) pages."
        case .noSuchPage: "This file doesn't have that page."
        case .tookTooLong: "This file took too long to read, so Context stopped."
        case .tooMuchMemory: "This file needs too much memory, so Context stopped reading it."
        case .visionNotReady: "Context is still getting ready to read pictures on this Mac. Try again in a few minutes."
        case .visionFailed: "macOS couldn't look for text in this picture."
        case .helperMissing: "Context can't read this file because part of the app is missing. Install Context again."
        case .helperFailed: "Something in this file stopped Context from reading it."
        }
    }
}
