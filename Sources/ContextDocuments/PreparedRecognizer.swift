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
        guard isSure || (try? String(contentsOf: Self.note, encoding: .utf8)) == Self.version() else {
            throw VisualDocumentError.visionNotReady
        }
        return try VisionTextRecognizer().recognizeText(in: image)
    }

    /// Vision keeps its models here, in a folder named after the program.
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/context-reader")
    /// Says which program on which macOS they were prepared for.
    private static let note = folder.appendingPathComponent("ready")

    static func prepare() throws {
        // Arabic has a model of its own. The other scripts share one.
        for text in ["Harbour lantern", "فوانيس الميناء"] {
            let sheet = try PagePicture.sheet(width: 800, height: 400)
            sheet.textPosition = CGPoint(x: 80, y: 180)
            let font = CTFontCreateUIFontForLanguage(.system, 60, nil)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(
                string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font as Any])), sheet)
            guard let image = sheet.makeImage() else { throw VisualDocumentError.visionNotReady }
            _ = try VisionTextRecognizer().recognizeText(in: image)
        }
        // Without the note every picture would ask for this again, which is
        // slow but not wrong.
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? version().write(to: note, atomically: false, encoding: .utf8)
    }

    /// macOS prepares them again for any change to either.
    private static func version() -> String {
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var build = [CChar](repeating: 0, count: size + 1)
        sysctlbyname("kern.osversion", &build, &size, nil, 0)
        let program = Bundle.main.executableURL.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) } ?? Data()
        let hash = SHA256.hash(data: program).map { String(format: "%02x", $0) }.joined()
        return build.prefix { $0 != 0 }.map { String(UnicodeScalar(UInt8(bitPattern: $0))) }.joined() + " " + hash
    }
}
