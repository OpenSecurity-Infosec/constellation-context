import Foundation

extension FileManager {
    /// True for a file that exists and may not be written. An atomic write
    /// would replace it anyway, because that needs only the folder.
    func isReadOnlyFile(at url: URL) -> Bool {
        fileExists(atPath: url.path) && !isWritableFile(atPath: url.path)
    }
}
