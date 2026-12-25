import ContextDomain
import CoreGraphics
import Darwin
import Foundation

/// What `context-reader` does. It reads the open file on standard input and
/// answers on standard output:
///
///     passages <format> [hidden] [prepared]
///                                    a line of JSON for each page, then "done"
///     sizes <format>                 JSON
///     page <format> <number> <side>  a line of JSON, then raw pixels
///     prepare                        "done". Reads no file
///
/// Only `ReaderHelper` starts it.
public enum ReaderTool {
    public static func main() -> Never {
        let arguments = Array(CommandLine.arguments.dropFirst())
        // Preparing goes on without its caller, or a tool that ends too soon
        // would never get it done. It opens no file, and it can't stay.
        if arguments == ["prepare"] { alarm(UInt32(ReaderHelper.Preparation.seconds)) } else { quitWithCaller() }
        // Frameworks may print. Only answers go out.
        let output = FileHandle(fileDescriptor: dup(1), closeOnDealloc: false)
        dup2(2, 1)
        guard confine() else { exit(1) }

        func send(_ reply: ReaderReply) throws { try output.write(contentsOf: JSONEncoder().encode(reply) + [UInt8(ascii: "\n")]) }
        do {
            do {
                if arguments == ["prepare"] {
                    try PreparedRecognizer.prepare()
                    try send(.done)
                } else {
                    try answer(arguments, file: input(), output: output, send: send)
                }
            } catch let error as VisualDocumentError { try send(.problem(error)) }
        } catch { exit(1) }
        exit(0)
    }

    private static func answer(
        _ arguments: [String], file: Data, output: FileHandle, send: (ReaderReply) throws -> Void
    ) throws {
        guard arguments.count >= 2, let format = DocumentFormat(rawValue: arguments[1]) else { throw VisualDocumentError.helperFailed }
        let isPDF = format == .pdf
        let recognizer = PreparedRecognizer(isSure: arguments.contains("prepared"))
        switch (arguments[0], arguments.count) {
        case ("passages", _):
            if isPDF {
                try PDFReader.read(file, includesHidden: arguments.contains("hidden"), recognizer: recognizer) { try send(.page($0)) }
            } else {
                try send(.page(ImageReader.read(file, recognizer: recognizer)))
            }
            try send(.done)
        case ("sizes", _):
            try output.write(contentsOf: JSONEncoder().encode(isPDF ? PDFReader.sizes(file) : [VisualImageIO.shownSize(file)]))
        case ("page", 4):
            guard let number = Int(arguments[2]), let side = Int(arguments[3]) else { throw VisualDocumentError.helperFailed }
            guard isPDF || number == 1 else { throw VisualDocumentError.noSuchPage }
            try output.write(contentsOf: isPDF
                ? PDFReader.picture(file, page: number, longSide: side) : VisualImageIO.picture(file, longSide: side))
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

    /// No network, no other programs and no writing, whatever the file does.
    /// The one exception is where Vision keeps the models it has prepared
    /// for this Mac. Without that it finds no words at all.
    ///
    /// Swift can't see `sandbox_init`, because its header calls it outdated.
    /// It works, and if it ever doesn't, nothing is read.
    private static func confine() -> Bool {
        typealias Start = @convention(c) (UnsafePointer<CChar>, UInt64, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32
        let caches = PreparedRecognizer.folder.path
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_init"),
              !caches.contains(where: { $0 == "\"" || $0 == "\\" }) else { return false }
        let rules = """
            (version 1)(allow default)(deny network*)(deny process-fork)(deny process-exec*)
            (deny file-write*)(allow file-write* (literal "/dev/null") (subpath "\(caches)"))
            """
        return unsafeBitCast(symbol, to: Start.self)(rules, 0, nil) == 0
    }
}
