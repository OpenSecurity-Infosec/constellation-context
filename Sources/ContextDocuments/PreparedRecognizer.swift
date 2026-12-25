import CoreGraphics
import CoreText
import CryptoKit
import Darwin
import Foundation

/// Vision in the helper, but only once macOS has its models ready. Otherwise
/// the time limit would stop the preparing half way, every time. See
/// `ReaderHelper.prepare`.
struct PreparedRecognizer: TextRecognizing {
    /// The caller has just had them prepared.
    let isSure: Bool

    func recognizeText(in image: CGImage) throws -> [RecognizedBlock] {
        guard try isSure || (try? String(contentsOf: Self.note, encoding: .utf8)) == Self.version() else {
            throw VisualDocumentError.visionNotReady
        }
        return try VisionTextRecognizer().recognizeText(in: image)
    }

    /// Vision keeps its models here, in a folder named after the program.
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/context-reader")
    /// Says which program on which macOS they were prepared for.
    private static let note = folder.appendingPathComponent("ready")

    static func prepare(waits: Bool) throws {
        try alone(in: folder, waits: waits) {
            // Another one may have done it while this one waited.
            if try (try? String(contentsOf: note, encoding: .utf8)) != version() { try prepareNow() }
        }
    }

    /// One at a time on this Mac. `contextctl` may be started again for each
    /// request, and many at once keep each other from ever finishing. The
    /// lock goes with its process, however that ends.
    static func alone(in folder: URL, waits: Bool, _ work: () throws -> Void) throws {
        let lock = open(folder.appendingPathComponent("preparing").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw VisualDocumentError.visionNotReady }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | (waits ? 0 : LOCK_NB)) == 0 else { throw VisualDocumentError.visionNotReady }
        try work()
    }

    private static func prepareNow() throws {
        // Arabic has a model of its own. The other scripts share one.
        for text in ["Harbour lantern", "فوانيس الميناء"] {
            let sheet = try PagePicture.sheet(width: 800, height: 400)
            sheet.textPosition = CGPoint(x: 80, y: 180)
            let font = CTFontCreateUIFontForLanguage(.system, 60, nil)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
                string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font as Any])), sheet)
            guard let image = sheet.makeImage() else { throw VisualDocumentError.visionNotReady }
            // Finding nothing means it doesn't work here, however it ended.
            guard try !VisionTextRecognizer().recognizeText(in: image).isEmpty else { throw VisualDocumentError.helperFailed }
        }
        // Without the note every picture would ask for this again, which is
        // slow but not wrong.
        try? version().write(to: note, atomically: false, encoding: .utf8)
    }

    /// macOS prepares them again for any change to either.
    private static func version() throws -> String {
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var build = [CChar](repeating: 0, count: size + 1)
        sysctlbyname("kern.osversion", &build, &size, nil, 0)
        // The jail only opens the real path. Without the program's bytes
        // every new version would pass for one that is ready.
        guard let path = ReaderJail.program, let program = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else {
            throw VisualDocumentError.visionNotReady
        }
        let hash = SHA256.hash(data: program).map { String(format: "%02x", $0) }.joined()
        return build.prefix { $0 != 0 }.map { String(UnicodeScalar(UInt8(bitPattern: $0))) }.joined() + " " + hash
    }
}
