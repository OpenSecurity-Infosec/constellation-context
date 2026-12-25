import ContextDomain
import CoreGraphics
import Darwin
import Foundation

/// What `context-reader` does. It reads the open file on standard input and
/// answers on standard output, in lines of JSON (`ReaderReply`):
///
///     passages <format> [hidden] [prepared | blind]
///                                    a line for each page, then "done"
///     sizes <format>                 a line for every few pages, then "done"
///     count <format>                 how many pages
///     page <format> <number> <side>  a line, then raw pixels, for the pane
///     draw <format> <number> <order> a line, then a PNG or JPEG, for an AI
///     prepare [wait]                 "done". Reads no file. If another one is
///                                    at it: waits for that, or gives up
///
/// Only `ReaderHelper` starts it.
public enum ReaderTool {
    public static func main() -> Never {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let isPreparing = arguments.first == "prepare"
        // Preparing goes on without its caller, or a tool that ends too soon
        // would never get it done. It opens no file, and it can't stay.
        if isPreparing { alarm(UInt32(ReaderHelper.Preparation.seconds)) } else { quitWithCaller() }
        // Frameworks may print. Only answers go out.
        let output = FileHandle(fileDescriptor: dup(1), closeOnDealloc: false)
        dup2(2, 1)
        func send(_ reply: ReaderReply) throws { try output.write(contentsOf: JSONEncoder().encode(reply) + [UInt8(ascii: "\n")]) }
        do {
            do {
                if isPreparing {
                    try? FileManager.default.createDirectory(at: PreparedRecognizer.folder, withIntermediateDirectories: true)
                    guard ReaderJail.close(canWrite: true) else { exit(1) }
                    try PreparedRecognizer.prepare(waits: arguments.contains("wait"))
                    try send(.done)
                } else {
                    let file = try input()
                    guard ReaderJail.close(canWrite: false) else { exit(1) }
                    try answer(arguments, file: file, output: output, send: send)
                }
            } catch let error as VisualDocumentError { try send(.problem(error)) }
        } catch { exit(1) }
        exit(0)
    }

    private static func answer(
        _ arguments: [String], file: Data, output: FileHandle, send: (ReaderReply) throws -> Void
    ) throws {
        #if DEBUG
        if arguments.first == "probe" { return try output.write(contentsOf: Data(ReaderProbe.run(arguments).utf8)) }
        #endif
        guard arguments.count >= 2, let format = DocumentFormat(rawValue: arguments[1]) else { throw VisualDocumentError.helperFailed }
        let isPDF = format == .pdf
        switch (arguments[0], arguments.count) {
        case ("passages", _):
            let recognizer = arguments.contains("blind") ? nil : PreparedRecognizer(isSure: arguments.contains("prepared"))
            if isPDF {
                try PDFReader.read(file, includesHidden: arguments.contains("hidden"), recognizer: recognizer) { try send(.page($0)) }
            } else {
                guard let recognizer else { throw VisualDocumentError.visionNotReady }
                try send(.page(ImageReader.read(file, recognizer: recognizer)))
            }
            try send(.done)
        case ("sizes", _):
            if isPDF { try PDFReader.sizes(file) { try send(.sizes($0)) } } else { try send(.sizes([VisualImageIO.shownSize(file)])) }
            try send(.done)
        // These two are about a page or two, so a file may have any number.
        case ("count", _): try send(.count(isPDF ? PDFReader.open(file, maxPages: .max).pageCount : 1))
        case ("page", 4):
            guard let number = Int(arguments[2]), let side = Int(arguments[3]) else { throw VisualDocumentError.helperFailed }
            guard isPDF || number == 1 else { throw VisualDocumentError.noSuchPage }
            try output.write(contentsOf: isPDF
                ? PDFReader.picture(file, page: number, longSide: side) : VisualImageIO.picture(file, longSide: side))
        case ("draw", 4):
            guard let number = Int(arguments[2]) else { throw VisualDocumentError.helperFailed }
            let order = try JSONDecoder().decode(PictureDrawing.Order.self, from: Data(arguments[3].utf8))
            let drawing = try isPDF
                ? PDFReader.withPage(number, of: file, maxPages: .max) { try PictureDrawing.page($0, order: order) }
                : PictureDrawing.image(file, format: format, order: order)
            try output.write(contentsOf: drawing.answer())
        default: throw VisualDocumentError.helperFailed
        }
    }

    /// Mapped, not read, so the file itself doesn't count as memory.
    private static func input() throws -> Data {
        var info = stat()
        guard fstat(0, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw VisualDocumentError.helperFailed }
        guard info.st_size > 0 else { throw VisualDocumentError.empty }
        guard let bytes = mmap(nil, Int(info.st_size), PROT_READ, MAP_PRIVATE, 0, 0), bytes != MAP_FAILED else {
            throw VisualDocumentError.damaged
        }
        return Data(bytesNoCopy: bytes, count: Int(info.st_size), deallocator: .none)
    }

    /// A caller that was killed can't stop us, so watch for that here. The
    /// watch runs on another thread, because this one may be stuck in a page.
    private static func quitWithCaller() {
        let caller = DispatchSource.makeProcessSource(identifier: getppid(), eventMask: .exit, queue: .global(qos: .userInitiated))
        caller.setEventHandler { _exit(1) }
        caller.activate()
        watch = caller
        // It was gone before the watch began.
        if getppid() == 1 { _exit(1) }
        // A last resort, if everything else fails.
        var limit = rlimit(rlim_cur: 1_800, rlim_max: 1_800)
        setrlimit(RLIMIT_CPU, &limit)
    }

    nonisolated(unsafe) private static var watch: (any DispatchSourceProcess)?
}
