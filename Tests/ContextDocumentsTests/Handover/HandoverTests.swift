@testable import ContextDocuments
import ContextDomain
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing

@Suite struct HandoverPictureTests {
    static func signIn(_ width: Int = 1200, _ height: Int = 800) -> CGImage {
        Made.image(width, height) { context in
            Made.write("Sign in to Example", context, x: 100, y: 600, size: 60)
            Made.write("Version 4.2.17", context, x: 100, y: 120, size: 40)
        }
    }

    @Test func signInPageArrivesAsThePicture() async throws {
        let url = try Made.file(Made.encode(Self.signIn(), "public.png"), "signin.png")
        let pieces = try await handOver(url)
        let picture = try #require(pieces.pictures.first)
        #expect(picture.mimeType == "image/png")
        #expect((picture.width, picture.height) == (1200, 800))
        let image = Made.open(picture.data)
        #expect((image.width, image.height) == (1200, 800))
        #expect(picture.label.contains("signin.png"))
        #expect(try await Made.recognized(picture.data).contains("4.2.17"))
    }

    @Test(arguments: [(PictureSize.large, 2576), (.standard, 1568)])
    func longestSideIsKept(size: PictureSize, side: Int) async throws {
        for width in [side, side + 1] {
            let url = try Made.file(Made.encode(Made.image(width, 400) { _ in }, "public.png"), "wide.png")
            let picture = try #require(try await handOver(url, HandoverRequest(size: size)).pictures.first)
            #expect(picture.width == side)
        }
    }

    @Test func costFollowsThePublishedFormula() {
        #expect(PictureSize.tokens(width: 28, height: 28) == 1)
        #expect(PictureSize.tokens(width: 29, height: 28) == 2)
        #expect(PictureSize.tokens(width: 2576, height: 1449) == 92 * 52)
        for (width, height) in [(5000.0, 5000.0), (1.0, 90_000.0), (612, 792), (2576, 2576)] {
            for size in [PictureSize.large, .standard] {
                let fit = size.fit(width: width, height: height)!
                #expect(max(fit.width, fit.height) <= size.longSide)
                #expect(PictureSize.tokens(width: fit.width, height: fit.height) <= size.maxTokens)
            }
        }
    }

    @Test func placeIsGoneAndPixelsAreNotTouched() async throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 45.25, kCGImagePropertyGPSLongitudeRef: "E",
        ], kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "MADEUPCAM"]]
        for (type, name) in [("public.jpeg", "a.jpg"), ("public.png", "a.png"), ("public.heic", "a.heic"), ("public.tiff", "a.tiff")] {
            var data = Made.encode(Self.signIn(), type, gps)
            #expect(Made.properties(data)[kCGImagePropertyGPSDictionary] != nil, "the test's own file needs a place")
            if type == "public.jpeg" { data += Data("AFTER_THE_END".utf8) }
            let picture = try #require(try await handOver(try Made.file(data, name)).pictures.first)
            let sent = Made.properties(picture.data)
            #expect(sent[kCGImagePropertyGPSDictionary] == nil)
            for secret in ["MADEUPCAM", "Exif", "eXIf", "AFTER_THE_END"] {
                #expect(picture.data.range(of: Data(secret.utf8)) == nil, "\(secret) in \(name)")
            }
            #expect(["image/png", "image/jpeg"].contains(picture.mimeType))
            // Cut out, not encoded again: the same compressed bytes.
            if type == "public.jpeg" { #expect(data.range(of: picture.data.suffix(2000)) != nil) }
        }
    }

    @Test func rotationIsAppliedAndACropFollowsIt() async throws {
        let image = Made.image(600, 400) { Made.quarters($0, CGRect(x: 0, y: 0, width: 600, height: 400)) }
        // 6: turn a quarter to the right to show it. Bottom left goes to top left.
        let url = try Made.file(Made.encode(image, "public.jpeg", [kCGImagePropertyOrientation: 6]), "turned.jpg")
        let whole = try #require(try await handOver(url).pictures.first)
        #expect((whole.width, whole.height) == (400, 600))
        let shown = Made.open(whole.data)
        #expect(Made.color(shown, 0.25, 0.25) == "blue")
        #expect(Made.color(shown, 0.75, 0.25) == "red")
        #expect(Made.color(shown, 0.25, 0.75) == "yellow")
        #expect(Made.color(shown, 0.75, 0.75) == "green")

        let part = PassageArea(page: 1, x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        let crop = try #require(try await handOver(url, HandoverRequest(part: .region(part))).pictures.first)
        #expect((crop.width, crop.height) == (200, 300))
        for (x, y) in [(0.1, 0.1), (0.9, 0.9), (0.5, 0.5)] { #expect(Made.color(Made.open(crop.data), x, y) == "green") }
    }

    @Test func onlyTheFirstPictureOfAGIFIsSent() async throws {
        func gif(_ colors: [CGColor]) -> Data {
            let data = NSMutableData()
            let destination = CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, colors.count, nil)!
            for color in colors {
                let frame = Made.image(40, 30) { Made.fill($0, color, CGRect(x: 0, y: 0, width: 40, height: 30)) }
                CGImageDestinationAddImage(destination, frame, nil)
            }
            precondition(CGImageDestinationFinalize(destination))
            return data as Data
        }
        let sent = try #require(try await handOver(try Made.file(gif([Made.red, Made.green, Made.blue]), "a.gif")).pictures.first)
        #expect(sent.mimeType == "image/png")
        #expect(CGImageSourceGetCount(CGImageSourceCreateWithData(sent.data as CFData, nil)!) == 1)
        #expect(Made.color(Made.open(sent.data), 0.5, 0.5) == "red")
        #expect(sent.label.contains("the first of 3 pictures"))
        let one = try #require(try await handOver(try Made.file(gif([Made.red]), "b.gif")).pictures.first)
        #expect(!one.label.contains("first of"))

        let webp = Data(base64Encoded: "UklGRhoAAABXRUJQVlA4TA0AAAAvAAAAEAcQERGIiP4HAA==")!
        let other = try #require(try await handOver(try Made.file(webp, "a.webp")).pictures.first)
        #expect(["image/png", "image/jpeg"].contains(other.mimeType) && other.width == 1)
    }

    @Test func heavyPictureIsMadeLighter() async throws {
        var limits = HandoverLimits()
        let data = Made.encode(Self.signIn(), "public.png")
        let url = try Made.file(data, "a.png")
        let first = try #require(try await handOver(url, limits: limits).pictures.first)
        limits.pictureBase64 = first.base64Count
        #expect(try await handOver(url, limits: limits).pictures.first == first)
        limits.pictureBase64 -= 1
        let lighter = try #require(try await handOver(url, limits: limits).pictures.first)
        #expect(lighter.base64Count <= limits.pictureBase64)
        #expect(lighter != first)
    }

    @Test func hugeAndDamagedPicturesAreRefused() async throws {
        // A PNG header that claims 100,000 x 100,000, with next to no data.
        var bomb = [UInt8](Made.encode(Made.image(4, 4) { _ in }, "public.png"))
        bomb.replaceSubrange(16..<24, with: [0, 1, 0x86, 0xA0, 0, 1, 0x86, 0xA0])
        let bombFile = try Made.file(Data(bomb), "bomb.png")
        await #expect(throws: HandoverError.tooManyPixels) { try await handOver(bombFile) }

        for type in ["public.png", "public.jpeg", "public.tiff", "com.compuserve.gif"] {
            let data = Made.encode(Self.signIn(), type)
            let url = try Made.file(data.prefix(data.count / 2), "half")
            await #expect(throws: HandoverError.damaged, "\(type)") { try await handOver(url) }
        }
    }

    @Test func limitsHoldAtAndPastEachEdge() async throws {
        let data = Made.encode(Made.image(100, 50) { _ in }, "public.png")
        let url = try Made.file(data, "a.png")
        var limits = HandoverLimits()
        (limits.pixels, limits.side, limits.fileBytes) = (5000, 100, data.count)
        #expect(try await handOver(url, limits: limits).pictures.count == 1)
        #expect(HandoverLimits().fileBytes == 100 * 1_048_576)
        var pixels = limits, side = limits, bytes = limits
        pixels.pixels -= 1
        side.side -= 1
        bytes.fileBytes -= 1
        #expect(await refusal(url, limits: pixels) == HandoverError.tooManyPixels)
        #expect(await refusal(url, limits: side) == HandoverError.tooManyPixels)
        #expect(await refusal(url, limits: bytes) == HandoverError.tooLarge(megabytes: 0))
    }

    @Test func leftOutPartOfAPictureIsPaintedOver() async throws {
        let url = try Made.file(Made.encode(Self.signIn(), "public.png"), "a.png")
        let version = Passage(id: "i1#2", text: "Version 4.2.17", place: "Image",
                              areas: [PassageArea(page: 1, x: 0.07, y: 0.79, width: 0.3, height: 0.08)])
        let title = Passage(id: "i1#1", text: "Sign in to Example", place: "Image",
                            areas: [PassageArea(page: 1, x: 0.07, y: 0.16, width: 0.5, height: 0.12)])
        let pieces = try await handOver(url, HandoverRequest(forms: [.picture, .words]), passages: [title, version], leaving: [version.mark])
        let read = try await Made.recognized(try #require(pieces.pictures.first).data)
        #expect(read.contains("Sign in") && !read.contains("4.2"))
        #expect(pieces.words.contains("Sign in to Example") && !pieces.words.contains("4.2"))
    }
}

@Suite struct HandoverPDFTests {
    static let kept = "The test window opens on Monday"
    static let hidden = "The total fee is 48200 crowns"

    /// Two paragraphs a page, and where they are.
    static func proposal(pages: Int = 1) -> (Data, [Passage]) {
        let data = Made.pdf(pages: pages) { context, _ in
            Made.write(kept, context, x: 72, y: 640, size: 24)
            Made.write(hidden, context, x: 72, y: 400, size: 24)
        }
        let passages = (1...pages).flatMap { page in
            [Passage(id: "p\(page)#1", text: kept, place: "Page \(page)", areas: [area(page, baseline: 640)]),
             Passage(id: "p\(page)#2", text: hidden, place: "Page \(page)", areas: [area(page, baseline: 400)])]
        }
        return (data, passages)
    }

    static func area(_ page: Int, baseline: Double) -> PassageArea {
        PassageArea(page: page, x: 72 / 612, y: (792 - baseline - 20) / 792, width: 400 / 612, height: 28 / 792)
    }

    @Test func pageArrivesAsPictureAndWords() async throws {
        let (data, passages) = Self.proposal()
        let pieces = try await handOver(try Made.file(data, "Scope.pdf"), passages: passages)
        let picture = try #require(pieces.pictures.first)
        #expect(picture.mimeType == "image/png")
        #expect(picture.label.contains("Page 1 of 1 of Scope.pdf"))
        #expect(pieces.words.contains(Self.kept) && pieces.words.contains(Self.hidden))
        // Shows that the next test can fail: unmarked, Vision does read it.
        #expect(try await Made.recognized(picture.data).contains("48200"))
    }

    @Test func leftOutParagraphIsInNeitherForm() async throws {
        let (data, passages) = Self.proposal()
        let url = try Made.file(data, "Scope.pdf")
        for size in [PictureSize.large, .standard] {
            let pieces = try await handOver(url, HandoverRequest(size: size), passages: passages, leaving: ["p1#2"])
            let picture = try #require(pieces.pictures.first)
            let read = try await Made.recognized(picture.data)
            #expect(read.contains("Monday"))
            #expect(!read.contains("48200") && !read.contains("fee") && !read.contains("crowns"))
            #expect(pieces.words.contains(Self.kept))
            #expect(!pieces.words.contains("48200") && !pieces.words.contains("p1#2"))
            #expect(picture.data.range(of: Data("48200".utf8)) == nil && picture.data.range(of: Data("%PDF".utf8)) == nil)
            // Solid black, corner to corner.
            let image = Made.open(picture.data), area = Self.area(1, baseline: 400)
            for x in stride(from: 0.0, through: 1, by: 0.05) {
                for y in stride(from: 0.0, through: 1, by: 0.1) {
                    #expect(Made.pixel(image, area.x + area.width * x, area.y + area.height * y) == [0, 0, 0])
                }
            }
        }
    }

    @Test func aCropOfACoveredPartGivesNothingAway() async throws {
        let (data, passages) = Self.proposal()
        let url = try Made.file(data, "Scope.pdf")
        // Cuts through the middle of the covered line.
        let area = Self.area(1, baseline: 400)
        let half = PassageArea(page: 1, x: area.x, y: area.y + area.height / 2, width: 0.4, height: 0.1)
        let open = try await handOver(url, HandoverRequest(part: .region(half)), passages: passages)
        #expect(open.words.contains("48200"))
        let pieces = try await handOver(url, HandoverRequest(part: .region(half)), passages: passages, leaving: ["p1#2"])
        let image = Made.open(try #require(pieces.pictures.first).data)
        for x in stride(from: 0.0, to: 1, by: 0.02) {
            for y in stride(from: 0.0, through: 0.13, by: 0.01) { #expect(Made.pixel(image, x, y) == [0, 0, 0]) }
        }
        #expect(Made.color(image, 0.5, 0.9) == "white")

        // In words, a covered part and an empty one read the same.
        let empty = PassageArea(page: 1, x: 0.1, y: 0.9, width: 0.4, height: 0.05)
        let covered = PassageArea(page: 1, x: area.x, y: area.y, width: 0.4, height: 0.02)
        let words = HandoverRequest(part: .region(empty), forms: [.words]), other = HandoverRequest(part: .region(covered), forms: [.words])
        #expect(try await handOver(url, words, passages: passages, leaving: ["p1#2"])
            == handOver(url, other, passages: passages, leaving: ["p1#2"]))
    }

    @Test func withoutAnAreaOnlyWordsAreSent() async throws {
        let (data, passages) = Self.proposal()
        let blind = [passages[0], Passage(id: "p1#2", text: Self.hidden, place: "Page 1")]
        let far = [passages[0], Passage(id: "p1#2", text: Self.hidden, place: "Page 1", areas: [Self.area(9, baseline: 400)])]
        for found in [blind, far] {
            let pieces = try await handOver(try Made.file(data, "Scope.pdf"), passages: found, leaving: ["p1#2"])
            #expect(pieces.pictures.isEmpty)
            #expect(pieces.words.contains("no picture can be sent"))
            #expect(pieces.words.contains(Self.kept) && !pieces.words.contains("48200"))
        }
    }

    @Test func marksThatDoNotFitStopEverything() async throws {
        let (data, passages) = Self.proposal()
        let url = try Made.file(data, "Scope.pdf")
        await #expect(throws: HandoverError.marksUnclear) { try await handOver(url, passages: passages, leaving: ["p7#7"]) }
        // No reader for the kind: the marks can't be found, so nothing goes.
        await #expect(throws: HandoverError.marksUnclear) { try await handOver(url, leaving: ["p1#2"]) }
        let file = try DocumentFile(reading: url)
        let maker = HandoverMaker(registry: .standard.adding(FixedReader(found: passages)))
        await #expect(throws: HandoverError.marksUnclear) {
            try await maker.make(HandoverRequest(), file: file, name: "a", marks: LeaveOut(ids: ["p1#2"], sourceHash: "old"))
        }
    }

    @Test func aPassageBringsItsPartOfThePage() async throws {
        let (data, passages) = Self.proposal()
        let url = try Made.file(data, "Scope.pdf")
        let pieces = try await handOver(url, HandoverRequest(part: .passage("p1#1")), passages: passages, leaving: ["p1#2"])
        #expect(pieces.words.contains(Self.kept))
        #expect(try await Made.recognized(try #require(pieces.pictures.first).data).contains("Monday"))
        for id in ["p1#2", "p1#3"] {
            await #expect(throws: HandoverError.noSuchPassage) {
                try await handOver(url, HandoverRequest(part: .passage(id)), passages: passages, leaving: ["p1#2"])
            }
        }
    }

    @Test(arguments: [0, 90, 180, 270], [false, true])
    func cropShowsThePartAskedFor(rotation: Int, moved: Bool) async throws {
        let crop = moved ? CGRect(x: 100, y: 150, width: 200, height: 300) : CGRect(x: 0, y: 0, width: 200, height: 300)
        let plain = Made.pdf(CGRect(x: 0, y: 0, width: 500, height: 600)) { context, _ in Made.quarters(context, crop) }
        let document = try #require(PDFDocument(data: plain)), page = try #require(document.page(at: 0))
        page.setBounds(crop, for: .cropBox)
        page.rotation = rotation
        let url = try Made.file(try #require(document.dataRepresentation()), "turned.pdf")

        // Clockwise from the top left, and where each lands after turning.
        let around = ["red", "green", "yellow", "blue"]
        let turned = (0..<4).map { around[($0 + 4 - rotation / 90) % 4] }
        let corners = [(0.0, 0.0), (0.5, 0.0), (0.5, 0.5), (0.0, 0.5)]
        let whole = try #require(try await handOver(url).pictures.first)
        #expect((whole.width > whole.height) == (rotation % 180 != 0))
        for (corner, color) in zip(corners, turned) {
            #expect(Made.color(Made.open(whole.data), corner.0 + 0.25, corner.1 + 0.25) == color)
            let region = PassageArea(page: 1, x: corner.0, y: corner.1, width: 0.5, height: 0.5)
            let image = Made.open(try #require(try await handOver(url, HandoverRequest(part: .region(region))).pictures.first).data)
            for (x, y) in [(0.05, 0.05), (0.95, 0.05), (0.05, 0.95), (0.95, 0.95)] {
                #expect(Made.color(image, x, y) == color, "\(rotation) \(corner)")
            }
        }
    }

    /// A word nobody could check may be a password. The passage "u" says there
    /// may be some.
    @Test func aPageWithUncheckedWordsIsNotSentAsAPicture() async throws {
        let (data, passages) = Self.proposal(pages: 2)
        let unchecked = Passage(id: "u1#2", text: "Page 1 has pictures", place: "Page 1", areas: [PassageArea(page: 1, x: 0, y: 0, width: 1, height: 1)])
        let pieces = try await handOver(try Made.file(data, "Two.pdf"), passages: passages + [unchecked])
        #expect(pieces.pictures.map(\.label).map { $0.prefix(10) } == ["Page 2 of "])
        #expect(pieces.words.contains("Page 1 of 2 isn't sent as a picture, because Context couldn't read all the words on it."))
    }

    @Test func missingPagesAreNamed() async throws {
        let (data, passages) = Self.proposal(pages: 12)
        let url = try Made.file(data, "Long.pdf")
        let pieces = try await handOver(url, HandoverRequest(maxTokens: 5_000), passages: passages)
        let sent = pieces.pictures.count
        #expect((1..<12).contains(sent))
        #expect(pieces.words.contains("Not sent: pages \(sent + 1)-12 of 12."))
        #expect(pieces.words.contains("\"pages\": [\(sent + 1), \(sent + 2)"))
        #expect(pieces.pictures.reduce(0) { $0 + $1.tokens } + textTokens(pieces.words) <= 5_000)

        let some = try await handOver(url, HandoverRequest(part: .pages([11, 3])), passages: passages)
        #expect(some.pictures.map(\.label).map { $0.prefix(10) } == ["Page 11 of", "Page 3 of "])
        await #expect(throws: HandoverError.noSuchPage(13, of: 12)) {
            try await handOver(url, HandoverRequest(part: .pages([13])), passages: passages)
        }
    }

    @Test func smallBudgetGivesASmallerPictureOrSaysSo() async throws {
        let (data, passages) = Self.proposal()
        let url = try Made.file(data, "Scope.pdf")
        let small = try await handOver(url, HandoverRequest(maxTokens: 900), passages: passages)
        #expect(try #require(small.pictures.first).tokens <= 900)
        let none = try await handOver(url, HandoverRequest(maxTokens: 300), passages: passages)
        #expect(none.pictures.isEmpty && none.words.contains("too small for a readable picture"))
        #expect(none.words.contains(Self.kept))
    }

    @Test func pictureCountAndTotalSizeHoldAtTheEdge() async throws {
        let small = Made.pdf(pages: 22, CGRect(x: 0, y: 0, width: 20, height: 20)) { context, _ in
            Made.quarters(context, CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        let url = try Made.file(small, "Small.pdf")
        func request(_ pages: Int) -> HandoverRequest {
            HandoverRequest(part: .pages(Array(1...pages)), forms: [.picture], maxTokens: 25_000)
        }
        let twenty = try await handOver(url, request(20))
        #expect(twenty.pictures.count == 20 && !twenty.words.contains("Not sent"))
        let more = try await handOver(url, request(21))
        #expect(more.pictures.count == 20 && more.words.contains("Not sent: pages 21 of 22. One answer holds at most 20 pictures."))

        var limits = HandoverLimits()
        limits.answerBase64 = twenty.pictures.prefix(3).reduce(0) { $0 + $1.base64Count }
        #expect(try await handOver(url, request(5), limits: limits).pictures.count == 3)
        limits.answerBase64 -= 1
        let fewer = try await handOver(url, request(5), limits: limits)
        #expect(fewer.pictures.count == 2 && fewer.words.contains("Not sent: pages 3-5 of 22."))
    }

    @Test func veryLongVeryLargeAndDamagedPDFs() async throws {
        let long = try Made.file(Made.pdf(pages: 50_000), "Long.pdf")
        let pieces = try await handOver(long, HandoverRequest(forms: [.picture]))
        #expect(!pieces.pictures.isEmpty && pieces.words.contains("-50000 of 50000"))

        let big = Made.pdf(CGRect(x: 0, y: 0, width: 2_000_000, height: 1_000_000)) { context, _ in
            Made.quarters(context, CGRect(x: 0, y: 0, width: 2_000_000, height: 1_000_000))
        }
        let picture = try #require(try await handOver(try Made.file(big, "Big.pdf")).pictures.first)
        #expect(max(picture.width, picture.height) <= 1568)

        let broken = try Made.file(Data("%PDF-1.7\nnothing here".utf8), "Broken.pdf")
        await #expect(throws: HandoverError.damaged) { try await handOver(broken) }

        let locked = try #require(PDFDocument(data: Self.proposal().0))
        let lockedURL = try Made.file(Data(), "Locked.pdf")
        #expect(locked.write(to: lockedURL, withOptions: [.ownerPasswordOption: "a", .userPasswordOption: "b"]))
        await #expect(throws: HandoverError.locked) { try await handOver(lockedURL, HandoverRequest(forms: [.picture])) }
    }

    @Test func aReaderThatNeverStopsIsLeftBehind() async throws {
        let (data, passages) = Self.proposal()
        let file = try DocumentFile(reading: try Made.file(data, "Scope.pdf"))
        var limits = HandoverLimits()
        limits.readerSeconds = 0.3
        limits.seconds = 7_200 // only the reader's own limit is tested here
        // Ignores being cancelled, as a system framework would.
        let stuck = FixedReader(found: passages) { await withCheckedContinuation { done in
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { done.resume() }
        } }
        let maker = HandoverMaker(registry: .standard.adding(stuck), limits: limits, abandoned: AbandonedWork())
        let start = ContinuousClock.now
        // Nobody knows whether a password is on the page, so it isn't shown.
        let pieces = try await maker.make(HandoverRequest(), file: file, name: "a", marks: .nothing)
        #expect(pieces.pictures.isEmpty && pieces.words.contains("Context couldn't read the words in this picture"))
        // With something left out, no words means nothing at all.
        await #expect(throws: HandoverError.tookTooLong) {
            try await maker.make(HandoverRequest(), file: file, name: "a", marks: LeaveOut(ids: ["p1#2"], sourceHash: file.hash))
        }
        let task = Task { try await HandoverMaker(registry: .standard.adding(stuck), abandoned: AbandonedWork()).make(HandoverRequest(), file: file, name: "a", marks: .nothing) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(600))
    }
}

@Suite struct AbandonedWorkTests {
    @Test func atMostTwoPiecesAreLeftBehind() async throws {
        let abandoned = AbandonedWork(), gate = DispatchSemaphore(value: 0)
        defer { for _ in 0..<4 { gate.signal() } }
        for _ in 0..<2 {
            await #expect(throws: HandoverError.tookTooLong) {
                try await Deadline(seconds: 0.05, abandoned: abandoned).run { gate.wait() }
            }
        }
        await #expect(throws: HandoverError.busy) { try await Deadline(seconds: 30, abandoned: abandoned).run {} }
        await #expect(throws: HandoverError.busy) { try await Deadline(seconds: 30, abandoned: abandoned).runAsync {} }
        // The whole way through, as an app would see it.
        let url = try Made.file(Made.encode(Made.image(20, 20) { _ in }, "public.png"), "a.png")
        let maker = HandoverMaker(registry: .standard, abandoned: abandoned), file = try DocumentFile(reading: url)
        await #expect(throws: HandoverError.busy) { try await maker.make(HandoverRequest(), file: file, name: "a", marks: .nothing) }

        // One ends, and work goes on.
        gate.signal()
        var pieces: [Handover]?
        for _ in 0..<500 where pieces == nil {
            pieces = try? await maker.make(HandoverRequest(), file: file, name: "a", marks: .nothing)
            if pieces == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        #expect(pieces?.pictures.count == 1)
    }
}

@Suite struct HandoverTextTests {
    @Test func textComesInPagesAndSaysWhatIsMissing() async throws {
        let text = (0..<2500).map { "line \($0)\n" }.joined()
        let url = try Made.file(Data(text.utf8), "log.txt")
        let pages = BlackOut.cover(text).pages(characters: HandoverMaker.pageCharacters).map(\.text)
        try #require(pages.joined() == text && pages.count > 2)
        let pieces = try await handOver(url, HandoverRequest(maxTokens: 4_000))
        #expect(pieces.words.contains("Not sent: pages 2-\(pages.count) of \(pages.count)."))
        #expect(textTokens(pieces.words) <= 4_000)
        #expect(try await handOver(url, HandoverRequest(part: .pages([2]))).words.contains(pages[1]))
        let cut = try await handOver(url, HandoverRequest(maxTokens: 600)).words
        #expect(cut.contains("[Cut here:") && textTokens(cut) <= 700)
        await #expect(throws: HandoverError.noRegions) {
            try await handOver(url, HandoverRequest(part: .region(PassageArea(page: 1, x: 0, y: 0, width: 1, height: 1))))
        }
    }

    @Test func leftOutTextIsGone() async throws {
        let url = try Made.file(Data("first\n\nsecret\n\nlast\n".utf8), "a.txt")
        let words = try await handOver(url, leaving: ["t1#2"]).words
        #expect(words.contains("first") && words.contains("last") && !words.contains("secret"))
    }

    @Test func factsAreJSON() async throws {
        let url = try Made.file(HandoverPDFTests.proposal(pages: 3).0, "Scope.pdf")
        let pieces = try await handOver(url, HandoverRequest(forms: [.data]))
        try #require(pieces.count == 2 && pieces.pictures.isEmpty)
        guard case .data(let json) = pieces[1] else { Issue.record("no data"); return }
        let facts = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(facts["pages"] as? Int == 3 && facts["kind"] as? String == "pdf" && facts["path"] as? String == "Scope.pdf")
    }

    @Test func rangesReadWell() {
        #expect(HandoverMaker.ranges([4, 5, 6, 9, 11, 12]) == "4-6, 9, 11-12")
    }
}

/// Passwords and keys nobody marked, in words and in pictures.
@Suite struct HandoverBlackOutTests {
    static let password = "Zebra-41x-Lamp"
    static let lines = ["The door opens on Monday", "Password:", password]

    static func passages(page: Int = 1, areas: Bool = true) -> [Passage] {
        lines.enumerated().map { index, text in
            Passage(id: "p\(page)#\(index + 1)", text: text, place: "", areas: areas ? [HandoverPDFTests.area(page, baseline: 640 - Double(index) * 120)] : [])
        }
    }

    static func draw(_ context: CGContext) {
        for (index, line) in lines.enumerated() { Made.write(line, context, x: 72, y: 640 - Double(index) * 120, size: 24) }
    }

    static func file(_ kind: String) throws -> URL {
        kind == "pdf" ? try Made.file(Made.pdf { context, _ in draw(context) }, "a.pdf")
            : try Made.file(Made.encode(Made.image(612, 792) { draw($0) }, "public.png"), "a.png")
    }

    static func tallied(_ work: () async throws -> [Handover]) async throws -> (pieces: [Handover], count: Int) {
        let tally = BlackOutTally()
        return (try await BlackOutTally.$current.withValue(tally) { try await work() }, tally.count)
    }

    @Test(arguments: ["pdf", "png"], [nil, [HandoverRequest.Form.words, .picture]] as [Set<HandoverRequest.Form>?])
    func aPasswordIsPaintedOver(kind: String, forms: Set<HandoverRequest.Form>?) async throws {
        let url = try Self.file(kind)
        let (pieces, count) = try await Self.tallied { try await handOver(url, HandoverRequest(forms: forms), passages: Self.passages()) }
        let picture = try #require(pieces.pictures.first)
        #expect(count == 1 && !pieces.words.contains("Zebra"))
        if kind == "pdf" || forms != nil { #expect(pieces.words.contains("Password:\n\(BlackOut.mark)")) }
        let image = Made.open(picture.data), area = HandoverPDFTests.area(1, baseline: 400)
        for x in stride(from: 0.0, through: 1, by: 0.05) {
            for y in stride(from: 0.0, through: 1, by: 0.1) { #expect(Made.pixel(image, area.x + area.width * x, area.y + area.height * y) == [0, 0, 0]) }
        }
        let read = try await Made.recognized(picture.data)
        #expect(read.contains("Monday") && !read.contains("Zebra") && !read.contains("Lamp"))
    }

    @Test func marksOfThePersonStayWhereTheyWere() async throws {
        let url = try Self.file("pdf")
        for leave in [["p1#1"], ["p1#3"], ["p1#1", "p1#3"]] {
            let (pieces, count) = try await Self.tallied { try await handOver(url, passages: Self.passages(), leaving: leave) }
            let image = Made.open(try #require(pieces.pictures.first).data)
            for index in 0..<3 {
                let area = HandoverPDFTests.area(1, baseline: 640 - Double(index) * 120)
                let isBlack = Made.pixel(image, area.x + 0.001, area.y + 0.002) == [0, 0, 0]
                #expect(isBlack == (leave.contains("p1#\(index + 1)") || index == 2), "\(leave) \(index)")
            }
            #expect(pieces.words.contains("Monday") == !leave.contains("p1#1") && !pieces.words.contains("Zebra"))
            // What the person left out is not counted: that would tell of it.
            #expect(count == (leave.contains("p1#3") ? 0 : 1))
        }
    }

    @Test func withoutAPlaceNoPictureIsSent() async throws {
        let far = Self.passages().map { Passage(id: $0.id, text: $0.text, place: "", areas: $0.areas.map { PassageArea(page: 9, x: $0.x, y: $0.y, width: $0.width, height: $0.height) }) }
        for (passages, message) in [(Self.passages(areas: false), "has no known place"), (far, "can't be painted over")] {
            let pieces = try await handOver(try Self.file("pdf"), HandoverRequest(forms: [.picture]), passages: passages)
            #expect(pieces.pictures.isEmpty && pieces.words.contains(message) && !pieces.words.contains("Zebra"))
        }
        // A line without a place that holds no secret does no harm.
        #expect(try await handOver(try Self.file("pdf"), passages: [Passage(id: "p1#1", text: "Hello", place: "")]).pictures.count == 1)
    }

    @Test func aPictureNobodyCanReadSaysSo() async throws {
        let pieces = try await handOver(try Self.file("png"))
        #expect(pieces.pictures.count == 1 && pieces.words.contains(BlackOut.uncheckedPictures))
        #expect(try await !handOver(try Self.file("png"), passages: Self.passages()).words.contains(BlackOut.uncheckedPictures))
    }

    @Test func aPictureInANote() async throws {
        let file = try DocumentFile(reading: try Self.file("png"))
        func picture(_ reader: FixedReader?) async throws -> (picture: HandoverPicture?, isChecked: Bool) {
            var limits = HandoverLimits()
            (limits.seconds, limits.readerSeconds) = (7_200, 7_200)
            let maker = HandoverMaker(registry: reader.map { DocumentRegistry.standard.adding($0) } ?? .standard, limits: limits, abandoned: AbandonedWork(), helper: .patient)
            return try await maker.picture(of: file, label: "a", marks: .nothing, size: .standard, budget: 8_000, maxBase64: 5_000_000, mayShrink: false)
        }
        let covered = try await picture(FixedReader(found: Self.passages()))
        let area = HandoverPDFTests.area(1, baseline: 400)
        #expect(covered.isChecked)
        #expect(Made.pixel(Made.open(try #require(covered.picture).data), area.x + area.width / 2, area.y + area.height / 2) == [0, 0, 0])
        let open = try await picture(nil)
        #expect(!open.isChecked && open.picture != nil)
        await #expect(throws: HandoverError.secretNotPlaced) { try await picture(FixedReader(found: Self.passages(areas: false))) }
        await #expect(throws: HandoverError.wordsNotChecked) { try await picture(FixedReader(found: [], wait: { throw DocumentError.unreadable })) }
        await #expect(throws: HandoverError.changedWhileReading) { try await picture(FixedReader(found: [], wait: { throw DocumentError.changedWhileReading })) }
    }

    @Test func aKeyAcrossTwoPagesOrACut() async throws {
        let key = "gh" + "p_" + "a8Kd03Lx92Mq5Vt71Zb64Nc08Rj35Hw29PfQ"
        for lead in stride(from: 9_960, through: 10_004, by: 4) {
            let text = String(repeating: "x ", count: lead / 2) + key + "\n" + String(repeating: "y ", count: 3_000)
            let url = try Made.file(Data(text.utf8), "a.txt")
            let (pieces, count) = try await Self.tallied { try await handOver(url, HandoverRequest(maxTokens: 25_000)) }
            #expect(!pieces.words.contains("a8Kd") && !pieces.words.contains("9PfQ") && pieces.words.contains(BlackOut.mark) && count == 1)
        }
        for lead in stride(from: 1_200, through: 1_500, by: 5) {
            let text = String(repeating: "x", count: lead) + " " + key + " " + String(repeating: "y ", count: 3_000)
            let words = try await handOver(try Made.file(Data(text.utf8), "a.txt"), HandoverRequest(maxTokens: 500)).words
            #expect(!words.contains("a8Kd") && !words.replacingOccurrences(of: BlackOut.mark, with: "").contains("[bl"))
        }
    }
}
