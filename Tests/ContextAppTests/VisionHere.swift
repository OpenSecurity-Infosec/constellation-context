@testable import ContextDocuments
import Foundation
import Testing

/// Text recognition runs in the reader's sandbox, and that only works on Apple
/// silicon: on an Intel Mac the helper's preparing always fails. Found out by
/// trying, here and not from a name, so a break on Apple silicon still fails.
enum VisionHere {
    static var isAppleSilicon: Bool {
        var value: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }

    /// After a new build macOS prepares Vision first, which on a busy Mac can
    /// take longer than one call waits.
    static func require() async throws {
        for _ in 0..<(isAppleSilicon ? 8 : 1) {
            do { return try await ReaderHelper().prepare() } catch VisualDocumentError.visionNotReady {}
        }
        if !isAppleSilicon { try Test.cancel(Comment(rawValue: skipReason)) }
        Issue.record("macOS didn't get text recognition ready in time")
    }

    static let skipReason = "Text recognition can't be prepared inside the reader's sandbox on this Intel Mac; it is only supported on Apple silicon"
}
