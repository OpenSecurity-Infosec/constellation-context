import AppKit
@testable import ContextDocuments
import ContextDomain
import Darwin
import Foundation
import Testing
import UniformTypeIdentifiers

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
              prepare*) echo '{"done":{}}' ;;
              *prepared) echo '{"page":{"_0":[{"id":"r1#1","text":"Hi","place":"Page 1","areas":[]}]}}'; echo '{"done":{}}' ;;
              *) echo '{"problem":{"_0":"visionNotReady"}}' ;;
            esac
            """)
        #expect(passages.map(\.text) == ["Hi"])
        #expect(try String(contentsOfFile: log, encoding: .utf8) == "passages pdf\nprepare wait\npassages pdf prepared\n")
    }

    /// An AI's request can't wait that long. It is told so at once, the
    /// preparing goes on, and later the same request works.
    @Test func aHandoverSaysThatPicturesAreStillBeingPrepared() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("helper"), ready = folder.appendingPathComponent("ready")
        try Data("""
            #!/bin/sh
            case "$*" in
              prepare*) while [ ! -e '\(ready.path)' ]; do [ -e "$0" ] || exit 1; sleep 0.1; done; echo '{"done":{}}' ;;
              *) if [ -e '\(ready.path)' ]; then echo '{"page":{"_0":[{"id":"i1#1","text":"Hi","place":"Image","areas":[{"page":1,"x":0,"y":0,"width":1,"height":1}]}]}}'; echo '{"done":{}}'
                 else echo '{"problem":{"_0":"visionNotReady"}}'; fi ;;
            esac
            """.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let picture = Fixtures.tempURL("wait").appendingPathExtension("png")
        try Fixtures.write(Fixtures.textImage(size: CGSize(width: 60, height: 40), lines: []).image, to: picture, utType: .png)
        defer { try? FileManager.default.removeItem(at: picture) }

        let file = try DocumentFile(reading: picture)
        let registry = DocumentRegistry.standard.adding(ImageReader(helper: ReaderHelper(executable: program)))
        var limits = HandoverLimits()
        (limits.seconds, limits.readerSeconds) = (7_200, 7_200)
        let maker = HandoverMaker(registry: registry, limits: limits, abandoned: AbandonedWork())
        for marks in [LeaveOut.nothing, LeaveOut(ids: ["i1#1"], sourceHash: file.hash)] {
            await #expect(throws: HandoverError.stillPreparing) {
                try await maker.make(HandoverRequest(), file: file, name: "a.png", marks: marks)
            }
        }
        await #expect(throws: HandoverError.stillPreparing) {
            try await maker.picture(of: file, label: "a", marks: .nothing, size: .standard, budget: 5_000, maxBase64: 1_000_000, mayShrink: true)
        }
        #expect(HandoverError.stillPreparing.message.contains("try again in a few minutes"))

        try Data().write(to: ready)
        let pieces = try await maker.make(HandoverRequest(forms: [.words]), file: file, name: "a.png", marks: .nothing)
        #expect(pieces.words.contains("Hi"))
    }

    /// Many short-lived callers must not start as many preparations.
    @Test func onlyOnePreparationRunsAtATime() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var ran = 0
        try PreparedRecognizer.alone(in: folder, waits: false) {
            #expect(throws: VisualDocumentError.visionNotReady) {
                try PreparedRecognizer.alone(in: folder, waits: false) { ran += 1 }
            }
        }
        #expect(ran == 0)
        try PreparedRecognizer.alone(in: folder, waits: true) { ran += 1 }
        #expect(ran == 1, "free again")
    }

    /// macOS may have a long line of other programs. A file waits for a while,
    /// a cancelled one not at all, and the preparing goes on.
    @Test func nobodyWaitsForeverForVision() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("helper")
        try Data("""
            #!/bin/sh
            case "$1" in
              prepare) while [ -e "$0" ]; do sleep 0.1; done ;;
              *) echo '{"problem":{"_0":"visionNotReady"}}' ;;
            esac
            """.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let task = Task { try await ReaderHelper(executable: program).prepare() }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }

        var limits = ReaderHelper.Limits()
        limits.visionSeconds = 0.2
        await #expect(throws: VisualDocumentError.visionNotReady) { try await ReaderHelper(executable: program, limits: limits).prepare() }
    }

    /// Where Vision can't be had at all, the rest of a PDF is still read.
    @Test func aPDFIsReadWithoutVisionWhereItNeverWorks() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("log").path
        let passages = try await read(with: """
            echo "$*" >> '\(log)'
            case "$*" in
              prepare*) echo '{"problem":{"_0":"helperFailed"}}' ;;
              *blind) echo '{"page":{"_0":[{"id":"p1#1","text":"Hi","place":"Page 1","areas":[]}]}}'; echo '{"done":{}}' ;;
              *) echo '{"problem":{"_0":"visionNotReady"}}' ;;
            esac
            """)
        #expect(passages.map(\.text) == ["Hi"])
        #expect(try String(contentsOfFile: log, encoding: .utf8) == "passages pdf\nprepare wait\npassages pdf blind\n")
    }

    @Test func whenVisionCannotBePreparedThatIsWhatIsSaid() async throws {
        await #expect(throws: VisualDocumentError.visionNotReady) {
            _ = try await read(with: #"[ "$1" = prepare ] || echo '{"problem":{"_0":"visionNotReady"}}'"#)
        }
    }

    /// The models are gone although they were prepared. It is tried once more,
    /// not again and again, and then a PDF still has its own text.
    @Test func afterOneNewTryAPDFIsReadWithoutVision() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("log").path
        let script = """
            echo "$*" >> '\(log)'
            case "$*" in
              prepare*) echo '{"done":{}}' ;;
              "passages pdf blind") echo '{"page":{"_0":[{"id":"p1#1","text":"Hi","place":"Page 1","areas":[]}]}}'; echo '{"done":{}}' ;;
              *) echo '{"problem":{"_0":"visionNotReady"}}' ;;
            esac
            """
        #expect(try await read(with: script).map(\.text) == ["Hi"])
        #expect(try String(contentsOfFile: log, encoding: .utf8) == "passages pdf\nprepare wait\npassages pdf prepared\npassages pdf blind\n")

        // A picture has nothing else, and isn't at fault.
        let picture = Fixtures.tempURL("gone").appendingPathExtension("png")
        try Fixtures.write(Fixtures.textImage(size: CGSize(width: 60, height: 40), lines: []).image, to: picture, utType: .png)
        defer { try? FileManager.default.removeItem(at: picture) }
        await #expect(throws: VisualDocumentError.visionNotReady) { _ = try await read(with: script, file: picture) }
    }

    /// Many files that fail together share one new preparation.
    @Test func filesThatFailTogetherShareOnePreparation() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("helper"), log = folder.appendingPathComponent("log")
        // Each first try ends only after all have begun.
        try Data("""
            #!/bin/sh
            case "$*" in
              prepare*) echo x >> '\(log.path)'; echo '{"done":{}}' ;;
              *prepared) echo '{"done":{}}' ;;
              *) mkdir '\(folder.path)'/$$; while [ $(ls -d '\(folder.path)'/[0-9]* | wc -l) -lt 3 ]; do sleep 0.05; done; echo '{"problem":{"_0":"visionNotReady"}}' ;;
            esac
            """.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let url = try Fixtures.temp(Data("%PDF-1.7 made up".utf8), "pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try DocumentFile(reading: url)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<3 { group.addTask { _ = try await ReaderHelper(executable: program).passages(of: file) } }
            try await group.waitForAll()
        }
        #expect(try String(contentsOf: log, encoding: .utf8) == "x\n")
    }

    // MARK: - Several builds on one Mac

    /// Vision keeps one set of models for each folder, and a build that
    /// prepares there takes it from the one before. This failed for every
    /// picture as soon as a second build had been started. Both builds here
    /// may be new or not: each is prepared first.
    @Test func anotherBuildPreparingDoesNotBreakThisOne() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = Fixtures.tempURL("two").appendingPathExtension("png")
        try Fixtures.write(Fixtures.textImage(size: CGSize(width: 900, height: 400), lines: [
            (text: "Harbour lantern opens at nine", at: CGPoint(x: 40, y: 180), fontSize: 48),
        ]).image, to: picture, utType: .png)
        defer { try? FileManager.default.removeItem(at: picture) }
        let file = try DocumentFile(reading: picture)
        /// The first try, as the helper answers it, without a second chance.
        func firstTry(_ helper: ReaderHelper) async throws -> String {
            String(decoding: try await helper.run(["passages", "png"], on: file), as: UTF8.self)
        }

        try await Fixtures.waitForVision()
        #expect(try await firstTry(ReaderHelper()).contains("opens at nine"))

        let copy = folder.appendingPathComponent("context-reader")
        try FileManager.default.copyItem(at: try #require(ReaderHelper.installed), to: copy)
        let sign = try Process.run(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["--force", "--sign", "-", "--identifier", "ctx.other-build", copy.path])
        sign.waitUntilExit()
        try #require(sign.terminationStatus == 0)
        let other = ReaderHelper(executable: copy)
        try await Fixtures.waitForVision(other)

        #expect(try await firstTry(other).contains("opens at nine"))
        #expect(try await firstTry(ReaderHelper()).contains("opens at nine"))
    }

    /// Tools that ended long ago must not fill the line.
    @Test func aHelperWaitingInLineLeavesWithItsCaller() async throws {
        let program = try #require(ReaderHelper.installed)
        let waiting = Task.detached {
            var id: pid_t = 0
            try FileManager.default.createDirectory(at: PreparedRecognizer.shared, withIntermediateDirectories: true)
            try PreparedRecognizer.alone(in: PreparedRecognizer.shared, waits: true) {
                let caller = Process(), output = Pipe()
                caller.executableURL = URL(fileURLWithPath: "/bin/sh")
                caller.arguments = ["-c", "'\(program.path)' prepare wait </dev/null >/dev/null 2>&1 & echo $!"]
                caller.standardOutput = output
                try caller.run()
                caller.waitUntilExit()
                id = pid_t(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                let end = ContinuousClock.now + .seconds(120)
                while kill(id, 0) == 0, .now < end { usleep(50_000) }
            }
            return id
        }
        let id = try await waiting.value
        #expect(id > 0 && kill(id, 0) != 0)
    }

    @Test func onlyOurOwnLeftoversAreTidiedAway() throws {
        let shared = try Self.folder()
        defer { try? FileManager.default.removeItem(at: shared) }
        let files = FileManager.default
        func make(_ path: String, _ text: String = "") throws {
            let url = shared.appendingPathComponent(path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let shell = try #require(PreparedRecognizer.name(ofFolderFor: "/bin/sh"))
        try make("\(shell)/programs", shared.path + "/no such program\n/bin/sh")
        try make("\(shell)/Library/a/B.bundle/model")
        try make("\(shell)/Library/a/B.tmp.1_2.bundle/model")
        try make("gone/programs", shared.path + "/no such program")
        try make("gone/Library/a/B.bundle/model")
        try make("replaced/programs", "/bin/sh")
        try make("replaced/Library/a/B.bundle/model")
        try make("unknown/B.tmp.1_2.bundle/model")
        try make("com.apple.e5rt.e5bundlecache/a/B.bundle/model")
        try make("ready")
        PreparedRecognizer.tidy(shared)
        func left() throws -> [String] { try files.subpathsOfDirectory(atPath: shared.path).filter { $0.hasSuffix("model") }.sorted() }
        let kept = ["\(shell)/Library/a/B.bundle/model", "unknown/B.tmp.1_2.bundle/model"]
        #expect(try left() == (kept + ["com.apple.e5rt.e5bundlecache/a/B.bundle/model"]).sorted())

        // Versions that shared one folder may still be in use for a while.
        try files.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -8 * 86_400)], ofItemAtPath: shared.appendingPathComponent("ready").path)
        PreparedRecognizer.tidy(shared)
        #expect(try left() == kept)
    }

    @Test func aFileThatChangesMeanwhileIsRefused() async throws {
        let pdf = try Fixtures.temp(Data("%PDF-1.7 made up".utf8), "pdf")
        await #expect(throws: DocumentError.changedWhileReading) {
            _ = try await read(with: #"echo more >> '\#(pdf.path)'; echo '{"done":{}}'"#, file: pdf)
        }
    }

    // MARK: - The jail, from inside

    /// What a hostile file could try after taking over the helper. Everything
    /// here works outside the jail, or the test would prove nothing.
    @Test func theJailKeepsEverythingOut() async throws {
        let name = "ctx-c18-jail-\(UUID().uuidString)"
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/\(name)")
        let folder = try Self.folder()
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let board = NSPasteboard(name: .init(name))
        defer {
            for place in [home, folder] { try? FileManager.default.removeItem(at: place) }
            board.releaseGlobally()
        }
        let mine = home.appendingPathComponent("made-up.txt").path, other = folder.appendingPathComponent("made-up.txt").path
        for path in [mine, other] { try Data("made up".utf8).write(to: URL(fileURLWithPath: path)) }
        board.clearContents()
        board.setString("made up", forType: .string)
        let (listener, port) = try Self.listen()
        let memory = shmget(IPC_PRIVATE, 4_096, IPC_CREAT | 0o600)
        defer {
            close(listener)
            shmctl(memory, IPC_RMID, nil)
        }

        // One service that stays allowed tells the helper where these are.
        let ownFolders = [_CS_DARWIN_USER_CACHE_DIR, _CS_DARWIN_USER_TEMP_DIR].map { (which: Int32) -> String in
            var path = [CChar](repeating: 0, count: 1_024)
            confstr(which, &path, path.count)
            let bytes = path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            return "/private" + String(decoding: bytes, as: UTF8.self)
        }
        var tries: [[String]] = [
            ["read", mine], ["look", mine], ["list", home.path], ["write", home.path + "/new"],
            ["read", other], ["look", other], ["list", folder.path], ["write", folder.path + "/new"],
            ["read", "/private/etc/hosts"], ["list", "/Volumes"], ["list", "/Applications"], ["list", "/Users"],
            ["pasteboard", name], ["connect", String(port)], ["run", "/usr/bin/true"], ["fork"], ["memory", String(memory)],
            // Another program's arguments can hold a password.
            ["arguments", String(getpid())],
            ["may", "appleevent-send"],
        ]
        for path in ownFolders { tries += [["look", path], ["list", path], ["write", path + name]] }
        tries += [
            "com.apple.pasteboard.1", "com.apple.SecurityServer", "com.apple.securityd.xpc", "com.apple.coreservices.appleevents",
            "com.apple.coreservices.launchservicesd", "com.apple.distributed_notifications@Uv3", "com.apple.windowserver.active",
            "com.apple.cfprefsd.agent", "com.apple.tccd", "com.apple.system.opendirectoryd.api", "com.apple.dnssd.service",
        ].map { ["service", $0] }

        let pdf = try DocumentFile(reading: Fixtures.temp(Data("%PDF-1.7 made up".utf8), "pdf"))
        defer { try? FileManager.default.removeItem(at: pdf.url) }
        func inside(_ what: [String]) async throws -> String {
            String(decoding: try await ReaderHelper().run(["probe"] + what, on: pdf), as: UTF8.self)
        }
        #expect(try await inside(["read", "/System/Library/CoreServices/SystemVersion.plist"]) == "got it", "the probe itself works")
        #expect(try await inside(["service", "com.apple.bsd.dirhelper"]) == "got it")
        for what in tries {
            #expect(ReaderProbe.run(["probe"] + what) == "got it", "outside: \(what)")
            if what[0] == "write" { try FileManager.default.removeItem(atPath: what[1]) }
            #expect(try await inside(what) == "refused", "inside: \(what)")
        }
        // Its own models: to read, not to change, or one file could leave
        // something for the next.
        let program = try #require(ReaderHelper.installed).path
        let models = PreparedRecognizer.shared.appendingPathComponent(try #require(PreparedRecognizer.name(ofFolderFor: program)))
        #expect(try await inside(["write", models.path + "/\(name)"]) == "refused")
        #expect(try await inside(["list", PreparedRecognizer.shared.path]) == "refused", "nor what other builds have")
    }

    private static func listen() throws -> (handle: Int32, port: UInt16) {
        let handle = socket(AF_INET, SOCK_STREAM, 0)
        var place = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        place.sin_family = sa_family_t(AF_INET)
        place.sin_addr.s_addr = inet_addr("127.0.0.1")
        let isOpen = withUnsafeMutablePointer(to: &place) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(handle, $0, size) == 0 && Darwin.listen(handle, 5) == 0 && getsockname(handle, $0, &size) == 0
            }
        }
        try #require(isOpen)
        return (handle, UInt16(bigEndian: place.sin_port))
    }

    /// Fonts, forms and pictures look the same as without the jail.
    @Test func pagesLookTheSameInsideTheJail() async throws {
        let notes = ["/Subtype /FreeText /Rect [72 600 300 630] /Contents (Written on top) /DA (/Helv 12 Tf 0 g)",
                     "/Subtype /Widget /FT /Tx /T (name) /V (Filled in name) /Rect [72 550 300 570] /DA (/Helv 12 Tf 0 g) /F 4",
                     "/Subtype /Stamp /Name /Approved /Rect [220 480 340 520] /F 4"].map { "<< /Type /Annot \($0) >>" }.joined(separator: " ")
        let scan = try Fixtures.scan([(text: "Harbour lantern book", at: CGPoint(x: 150, y: 400), fontSize: 70)])
        let data = Fixtures.rawPDF([.init(Fixtures.showScan + Fixtures.line("Harbour lanterns", 72, 700), resources: Fixtures.scanResources, more: "/Annots [\(notes)]")], objects: [scan])
        let url = try Fixtures.temp(data, "pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let inside = try await ReaderHelper().run(["page", "pdf", "1", "800"], on: DocumentFile(reading: url)), outside = try PDFReader.picture(data, page: 1, longSide: 800)
        // The edges of a scaled picture come out one or two shades off.
        let pixels = [inside, outside].map { [UInt8]($0.drop { $0 != 10 }) }
        try #require(pixels[0].count == pixels[1].count && pixels[0].count > 800 * 600 * 4)
        #expect(zip(pixels[0], pixels[1]).allSatisfy { abs(Int($0) - Int($1)) <= 4 })
    }

    /// Lines on the way, so the limit for one page can't stop a long file.
    @Test func sizesComeAFewAtATime() async throws {
        let page = Fixtures.RawPage(Fixtures.line("Harbour", 72, 700))
        let url = try Fixtures.temp(Fixtures.rawPDF(Array(repeating: page, count: 250)), "pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try DocumentFile(reading: url)
        #expect(try await ReaderHelper().run(["sizes", "pdf"], on: file).split(separator: 10).count == 4)
        #expect(try await ReaderHelper().pageCount(of: file) == 250)
    }

    /// Without the helper there is no picture. So nothing opens one here.
    @Test func picturesForAnAIAreNeverDrawnInThisProcess() async throws {
        let png = Fixtures.tempURL("never").appendingPathExtension("png")
        try Fixtures.write(Fixtures.textImage(size: CGSize(width: 60, height: 40), lines: []).image, to: png, utType: .png)
        let pdf = try Fixtures.temp(Fixtures.rawPDF([.init(Fixtures.line("Harbour", 72, 700))]), "pdf")
        defer { for url in [png, pdf] { try? FileManager.default.removeItem(at: url) } }
        let maker = HandoverMaker(registry: .standard, abandoned: AbandonedWork(), helper: ReaderHelper(executable: nil))
        for url in [png, pdf] {
            let file = try DocumentFile(reading: url)
            await #expect(throws: HandoverError.unreadable) { try await maker.make(HandoverRequest(), file: file, name: "a", marks: .nothing) }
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
    @Test(.timeLimit(.minutes(60)), arguments: hostile.indices)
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
            // A scan waits for Vision, and macOS may not have it ready in time.
            #expect([.tookTooLong, .tooMuchMemory, .damaged, .helperFailed, .visionNotReady].contains(error))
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

    @Test(.timeLimit(.minutes(60))) func cancellingStopsTheHelperAndLetsTheLineGoOn() async throws {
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

    @Test(.timeLimit(.minutes(60))) func nothingIsLeftAfterManyReadsAndCancels() async throws {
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

    @Test(.timeLimit(.minutes(60))) func theHelperEndsWhenItsCallerIsKilled() async throws {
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
