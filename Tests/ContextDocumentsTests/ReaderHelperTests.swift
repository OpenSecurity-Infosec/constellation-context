@testable import ContextDocuments
import ContextDomain
import Darwin
import Foundation
import Testing

/// The helper process: its limits, its end, and what is said when it fails.
/// Nothing here passes or fails on how fast this Mac is.
@Suite(.serialized) struct ReaderHelperTests {
    // MARK: - Limits

    @Test func limitsAreCountedFromTheStartAndFromTheLastPage() {
        var limits = ReaderHelper.Limits()
        (limits.pageSeconds, limits.totalSeconds, limits.memory, limits.output) = (30, 900, 1_000, 500)
        func problem(_ start: Int, _ page: Int, memory: Int = 0, output: Int = 0) -> VisualDocumentError? {
            limits.problem(sinceStart: .seconds(start), sincePage: .seconds(page), memory: memory, output: output)
        }
        #expect(problem(29, 29) == nil)
        #expect(problem(31, 31) == .tookTooLong)
        #expect(problem(600, 5) == nil, "a long scan that keeps giving pages goes on")
        #expect(problem(901, 1) == .tookTooLong)
        #expect(problem(1, 1, memory: 1_001) == .tooMuchMemory)
        #expect(problem(1, 1, output: 501) == .tooMuchMemory)
    }

    // MARK: - Helpers that misbehave

    /// A shell script in the helper's place.
    private func read(with script: String, limits: ReaderHelper.Limits = .init(), file: URL? = nil) async throws -> [Passage] {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("helper")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let pdf = try file ?? Fixtures.temp(Data("%PDF-1.7 made up".utf8), "pdf")
        defer { try? FileManager.default.removeItem(at: pdf) }
        return try await ReaderHelper(executable: program, limits: limits).passages(of: DocumentFile(reading: pdf))
    }

    private static func folder() throws -> URL {
        let folder = Fixtures.tempURL("helper")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func aHelperThatNeverAnswersIsStopped() async throws {
        var limits = ReaderHelper.Limits()
        limits.pageSeconds = 0.2
        await #expect(throws: VisualDocumentError.tookTooLong) { _ = try await read(with: "exec sleep 100000", limits: limits) }
    }

    @Test func aHelperThatTakesTooMuchMemoryIsStopped() async throws {
        var limits = ReaderHelper.Limits()
        limits.memory = 1
        await #expect(throws: VisualDocumentError.tooMuchMemory) { _ = try await read(with: "exec sleep 100000", limits: limits) }
    }

    @Test func anEndlessAnswerIsStopped() async throws {
        var limits = ReaderHelper.Limits()
        limits.output = 1_000_000
        await #expect(throws: VisualDocumentError.tooMuchMemory) { _ = try await read(with: "exec yes", limits: limits) }
    }

    @Test(arguments: [
        "exit 0", "exit 1", "echo nonsense", "kill -9 $$",
        // Some pages and then nothing: never a shorter file without a word.
        #"echo '{"page":{"_0":[{"id":"p1#1","text":"Hi","place":"Page 1","areas":[]}]}}'"#,
        #"echo '{"page":{"_0":[]}}'; kill -9 $$"#,
        #"echo '{"done":{}}'; echo '{"page":{"_0":[]}}'"#,
    ])
    func aHelperThatDiesOrTalksNonsenseIsAnError(_ script: String) async throws {
        await #expect(throws: VisualDocumentError.helperFailed) { _ = try await read(with: script) }
    }

    @Test func aMissingHelperIsAPlainSentence() async throws {
        let pdf = try Fixtures.temp(Data("%PDF-1.7 made up".utf8), "pdf")
        defer { try? FileManager.default.removeItem(at: pdf) }
        for place in [nil, Fixtures.tempURL("nowhere")] {
            await #expect(throws: VisualDocumentError.helperMissing) {
                _ = try await DocumentRegistry.standard.adding(PDFReader(helper: ReaderHelper(executable: place))).open(pdf)
            }
        }
        #expect(VisualDocumentError.helperMissing.message.contains("Install Context again"))
    }

    /// The first picture on a Mac waits for a job of its own, then is read.
    @Test func visionIsPreparedOnceAndThenTheFileIsRead() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("log").path
        let passages = try await read(with: """
            echo "$*" >> '\(log)'
            case "$*" in
              prepare) echo '{"done":{}}' ;;
              *prepared) echo '{"page":{"_0":[{"id":"r1#1","text":"Hi","place":"Page 1","areas":[]}]}}'; echo '{"done":{}}' ;;
              *) echo '{"problem":{"_0":"visionNotReady"}}' ;;
            esac
            """)
        #expect(passages.map(\.text) == ["Hi"])
        #expect(try String(contentsOfFile: log, encoding: .utf8) == "passages pdf\nprepare\npassages pdf prepared\n")
    }

    @Test func whenVisionCannotBePreparedThatIsWhatIsSaid() async throws {
        await #expect(throws: VisualDocumentError.visionNotReady) {
            _ = try await read(with: #"[ "$1" = prepare ] || echo '{"problem":{"_0":"visionNotReady"}}'"#)
        }
    }

    @Test func aFileThatChangesMeanwhileIsRefused() async throws {
        let pdf = try Fixtures.temp(Data("%PDF-1.7 made up".utf8), "pdf")
        await #expect(throws: DocumentError.changedWhileReading) {
            _ = try await read(with: #"echo more >> '\#(pdf.path)'; echo '{"done":{}}'"#, file: pdf)
        }
    }

    // MARK: - Hostile files, the real helper

    /// A copy with a name of its own, so a test can tell which processes are
    /// its own while other suites read files too.
    private final class OwnHelper {
        let folder: URL
        let url: URL
        init() throws {
            folder = try ReaderHelperTests.folder()
            url = folder.appendingPathComponent("context-reader")
            try FileManager.default.copyItem(at: #require(ReaderHelper.installed), to: url)
        }
        deinit { try? FileManager.default.removeItem(at: folder) }

        var running: Int {
            var ids = [pid_t](repeating: 0, count: 20_000)
            let count = Int(proc_listallpids(&ids, Int32(ids.count * MemoryLayout<pid_t>.size)))
            return ids.prefix(max(0, count)).filter { id in
                var path = [CChar](repeating: 0, count: 4_096)
                guard proc_pidpath(id, &path, 4_096) > 0 else { return false }
                return path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }.contains(folder.lastPathComponent)
            }.count
        }

        /// They end on their own thread, so give them time. Never returns if
        /// one stays, which the time limit of the test turns into a failure.
        func allGone() async throws { while running > 0 { try await Task.sleep(for: .milliseconds(20)) } }
        func hasStarted(_ count: Int = 1) async throws { while running < count { try await Task.sleep(for: .milliseconds(5)) } }
    }

    static let hostile: [(name: String, data: @Sendable () throws -> Data)] = [
        ("nested forms", { Fixtures.nestedForms() }),
        ("a small stream that unpacks to 800 MB", {
            let part = Data(String(repeating: "0 0 m ", count: 1 << 17).utf8)
            var all = Data(capacity: part.count * 256)
            for _ in 0..<256 { all.append(part) }
            return Fixtures.rawPDF([.init("/X Do /X Do /X Do /X Do\n", resources: Fixtures.scanResources)], objects: [
                Fixtures.stream("/Type /XObject /Subtype /Form /BBox [0 0 612 792] /Filter /FlateDecode", try Fixtures.zlib(all)),
            ])
        }),
        ("a 40,000 x 40,000 image", {
            let rows = try Fixtures.zlib(Data(count: 40_000 * 5_000))
            return Fixtures.rawPDF([.init(Fixtures.showScan, resources: Fixtures.scanResources)], objects: [
                Fixtures.stream("/Type /XObject /Subtype /Image /Width 40000 /Height 40000 /BitsPerComponent 1 /ColorSpace /DeviceGray /Filter /FlateDecode", rows),
            ])
        }),
        ("a JBIG2 bomb", {
            func number(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
            let side = number(60_000)
            // Page information, then one region the size of the page.
            let page = number(0) + [48, 0, 1] + number(19) + side + side + number(0) + number(0) + [0, 0, 0]
            let body = side + side + number(0) + number(0) + [0, 0, 3, 0xFF, 0xFD, 0xFF, 2, 0xFE, 0xFE, 0xFE] + Data(count: 64) + [0xFF, 0xAC]
            let region = number(1) + [38, 0, 1] + number(UInt32(body.count)) + body
            return Fixtures.rawPDF([.init(Fixtures.showScan, resources: Fixtures.scanResources)], objects: [
                Fixtures.stream("/Type /XObject /Subtype /Image /Width 60000 /Height 60000 /BitsPerComponent 1 /ColorSpace /DeviceGray /Filter /JBIG2Decode", page + region),
            ])
        }),
        ("a JPEG 2000 bomb", {
            func word(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 255), UInt8(value & 255)] }
            func long(_ value: Int) -> [UInt8] { word(value >> 16) + word(value) }
            let side = long(60_000)
            var data: [UInt8] = [0xFF, 0x4F, 0xFF, 0x51] + word(41) + word(0) + side + side + long(0) + long(0)
            data += side + side + long(0) + long(0) + word(1) + [7, 1, 1]
            data += [0xFF, 0x52] + word(12) + [0, 0, 0, 1, 0, 5, 4, 4, 0, 1]
            data += [0xFF, 0x5C] + word(19) + [0x40] + [UInt8](repeating: 0x40, count: 16)
            data += [0xFF, 0x90] + word(10) + word(0) + long(0) + [0, 1, 0xFF, 0x93] + [UInt8](repeating: 0, count: 4_096) + [0xFF, 0xD9]
            return Fixtures.rawPDF([.init(Fixtures.showScan, resources: Fixtures.scanResources)], objects: [
                Fixtures.stream("/Type /XObject /Subtype /Image /Width 60000 /Height 60000 /Filter /JPXDecode", Data(data)),
            ])
        }),
    ]

    /// Read, or refused with a reason. Either way it ends, the helper is gone
    /// and this process didn't grow.
    @Test(.timeLimit(.minutes(10)), arguments: hostile.indices)
    func aHostileFileEndsWithinTheLimits(_ index: Int) async throws {
        let url = try Fixtures.temp(Self.hostile[index].data(), "pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let own = try OwnHelper()
        var limits = ReaderHelper.Limits()
        (limits.pageSeconds, limits.memory) = (3, 300 * 1_048_576)
        let file = try DocumentFile(reading: url)
        let before = Fixtures.footprint()
        do {
            _ = try await PDFReader(helper: ReaderHelper(executable: own.url, limits: limits)).passages(of: file)
        } catch let error as VisualDocumentError {
            #expect([.tookTooLong, .tooMuchMemory, .damaged, .helperFailed].contains(error))
        }
        try await own.allGone()
        // Generous: other suites draw in this process at the same time.
        #expect(Fixtures.footprint() < before + 1_024 * 1_048_576)
    }

    // MARK: - Cancelling and leftovers

    /// With limits this wide only the cancel can end it.
    private func patient(_ own: OwnHelper) -> PDFReader {
        var limits = ReaderHelper.Limits()
        (limits.pageSeconds, limits.totalSeconds) = (100_000, 100_000)
        return PDFReader(helper: ReaderHelper(executable: own.url, limits: limits))
    }

    @Test(.timeLimit(.minutes(5))) func cancellingStopsTheHelperAndLetsTheLineGoOn() async throws {
        let url = try Fixtures.temp(Fixtures.nestedForms(), "pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let own = try OwnHelper()
        let reader = patient(own), file = try DocumentFile(reading: url)
        // Three run, and the others wait for their turn.
        let tasks = (0..<6).map { _ in Task { try await reader.passages(of: file) } }
        try await own.hasStarted(3)
        for task in tasks {
            task.cancel()
            await #expect(throws: CancellationError.self) { _ = try await task.value }
        }
        try await own.allGone()
    }

    @Test(.timeLimit(.minutes(10))) func nothingIsLeftAfterManyReadsAndCancels() async throws {
        let url = try Fixtures.temp(Fixtures.manualPDF(pages: [.init(textOps: [(text: "Harbour lanterns guide the ferry", x: 72, y: 700, size: 14)])]), "pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let own = try OwnHelper()
        let reader = patient(own), file = try DocumentFile(reading: url)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for number in 0..<200 {
                group.addTask {
                    let read = Task { try await reader.passages(of: file) }
                    // Half are cancelled, at any moment of their life.
                    if number.isMultiple(of: 2) {
                        try await Task.sleep(for: .milliseconds(Int.random(in: 0..<3_000)))
                        read.cancel()
                        _ = try? await read.value
                    } else {
                        #expect(try await read.value.count == 1)
                    }
                }
            }
            try await group.waitForAll()
        }
        try await own.allGone()
    }

    @Test(.timeLimit(.minutes(5))) func theHelperEndsWhenItsCallerIsKilled() async throws {
        let url = try Fixtures.temp(Fixtures.nestedForms(), "pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let own = try OwnHelper()
        // The shell stands in for the app. `; :` keeps it from handing its
        // own process over to the helper.
        let caller = Process()
        caller.executableURL = URL(fileURLWithPath: "/bin/sh")
        caller.arguments = ["-c", "\"$0\" passages pdf < \"$1\" > /dev/null; :", own.url.path, url.path]
        try caller.run()
        try await own.hasStarted()
        // Long enough to be inside the page, not that the result needs it.
        try await Task.sleep(for: .milliseconds(300))
        kill(caller.processIdentifier, SIGKILL)
        try await own.allGone()
    }

    // MARK: - Pages for the pane

    @Test func aPageComesAsAPictureWithWebLinksOnly() async throws {
        let links = [
            "/A << /S /URI /URI (https://example.com/plan) >>", "/A << /S /URI /URI (file:///etc/hosts) >>",
            "/A << /S /Launch /F (/Applications/Calculator.app) >>", "/A << /S /URI /URI (javascript:alert) >>",
            "/A << /S /GoToR /F (other.pdf) /D [0 /Fit] >>", "/A << /S /URI /URI (mailto:a@example.com) >>",
        ].enumerated().map { "<< /Type /Annot /Subtype /Link /Rect [72 \(700 - 40 * $0) 172 \(720 - 40 * $0)] \($1) >>" }
        let data = Fixtures.rawPDF([
            .init("1 0 0 rg 0 396 612 396 re f\n", more: "/Annots [\(links.joined(separator: " "))]"),
            .init("", more: "/Rotate 90"),
        ])
        let url = try Fixtures.temp(data, "pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let document = try await DocumentRegistry.context.open(url)
        let helper = ReaderHelper()
        #expect(try await helper.pageSizes(of: document) == [CGSize(width: 612, height: 792), CGSize(width: 792, height: 612)])

        let first = try await helper.picture(ofPage: 1, in: document, longSide: 792)
        #expect(first.image.width == 612 && first.image.height == 792)
        #expect(first.links.map(\.url.absoluteString) == ["https://example.com/plan"])
        let dark = try Fixtures.darkPixels(first.image)
        #expect(!dark.dark.contains(true))
        #expect(first.image.dataProvider?.data.map { CFDataGetBytePtr($0)[1] } == 0, "red at the top")

        let second = try await helper.picture(ofPage: 2, in: document, longSide: 792)
        #expect(second.image.width == 792 && second.image.height == 612)
        await #expect(throws: VisualDocumentError.noSuchPage) { _ = try await helper.picture(ofPage: 3, in: document, longSide: 792) }
    }

    @Test func aPictureOfTheWrongSizeIsRefused() throws {
        let header = Data(#"{"width":2,"height":2,"links":[{"area":{"page":1,"x":0,"y":0,"width":1,"height":1},"url":"file:///etc/hosts"}]}"#.utf8)
        #expect(PagePicture(answer: header + [10] + Data(count: 16))?.links == [])
        #expect(PagePicture(answer: header + [10] + Data(count: 15)) == nil)
        #expect(PagePicture(answer: Data(#"{"width":99999,"height":2,"links":[]}"#.utf8) + [10]) == nil)
        #expect(PagePicture(answer: Data()) == nil)
    }
}
