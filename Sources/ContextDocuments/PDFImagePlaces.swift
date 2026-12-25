import CoreGraphics
import Foundation

/// Finds where a page shows images, from its drawing commands. Words inside
/// an image are words PDFKit can't give.
final class PDFImagePlaces {
    /// In the page's own space.
    private(set) var places: [CGRect] = []
    /// There was more to follow than we follow. Then assume the worst.
    private(set) var isUnsure = false

    private var matrix = CGAffineTransform.identity
    private var saved: [CGAffineTransform] = []
    private var depth = 0
    private var steps = 0
    private static let maxDepth = 12
    private static let maxSteps = 20_000

    init(_ page: CGPDFPage) { scan(CGPDFContentStreamCreateWithPage(page)) }

    private func scan(_ stream: CGPDFContentStreamRef) {
        defer { CGPDFContentStreamRelease(stream) }
        guard let table = CGPDFOperatorTableCreate() else { return }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { _, info in PDFImagePlaces.from(info)?.save() }
        CGPDFOperatorTableSetCallback(table, "Q") { _, info in PDFImagePlaces.from(info)?.restore() }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in PDFImagePlaces.from(info)?.move(scanner) }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in PDFImagePlaces.from(info)?.show(scanner) }
        // The end of an image written inside the commands.
        CGPDFOperatorTableSetCallback(table, "EI") { _, info in PDFImagePlaces.from(info)?.addImage() }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        CGPDFScannerScan(scanner)
    }

    private static func from(_ info: UnsafeMutableRawPointer?) -> PDFImagePlaces? {
        info.map { Unmanaged<PDFImagePlaces>.fromOpaque($0).takeUnretainedValue() }
    }

    private func save() { if saved.count < 1_000 { saved.append(matrix) } else { isUnsure = true } }
    private func restore() { matrix = saved.popLast() ?? matrix }

    /// An image always fills the unit square.
    private func addImage() { places.append(CGRect(x: 0, y: 0, width: 1, height: 1).applying(matrix)) }

    private func move(_ scanner: CGPDFScannerRef) {
        var numbers = [CGPDFReal](repeating: 0, count: 6)
        for at in (0..<6).reversed() { guard CGPDFScannerPopNumber(scanner, &numbers[at]) else { return } }
        matrix = Self.transform(numbers).concatenating(matrix)
    }

    private func show(_ scanner: CGPDFScannerRef) {
        var name: UnsafePointer<CChar>?
        var stream: CGPDFStreamRef?
        var kind: UnsafePointer<CChar>?
        let commands = CGPDFScannerGetContentStream(scanner)
        guard CGPDFScannerPopName(scanner, &name), let name,
              let object = CGPDFContentStreamGetResource(commands, "XObject", name),
              CGPDFObjectGetValue(object, .stream, &stream), let stream,
              let about = CGPDFStreamGetDictionary(stream),
              CGPDFDictionaryGetName(about, "Subtype", &kind), let kind
        else { return }
        steps += 1
        guard steps < Self.maxSteps else { return isUnsure = true }
        switch String(cString: kind) {
        case "Image": addImage()
        case "Form":
            guard depth < Self.maxDepth else { return isUnsure = true }
            let (outside, stack) = (matrix, saved)
            depth += 1
            defer { (matrix, saved, depth) = (outside, stack, depth - 1) }
            var list: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(about, "Matrix", &list), let list, CGPDFArrayGetCount(list) == 6 {
                var numbers = [CGPDFReal](repeating: 0, count: 6)
                for at in 0..<6 { CGPDFArrayGetNumber(list, at, &numbers[at]) }
                matrix = Self.transform(numbers).concatenating(matrix)
            }
            var resources: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(about, "Resources", &resources)
            scan(CGPDFContentStreamCreateWithStream(stream, resources ?? about, commands))
        default: break
        }
    }

    private static func transform(_ n: [CGPDFReal]) -> CGAffineTransform {
        CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
    }
}
