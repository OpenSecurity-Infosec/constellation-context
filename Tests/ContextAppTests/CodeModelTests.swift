import AppKit
@testable import ContextApp
import ContextDomain
@testable import ContextStore
import ContextVault
import Foundation
import Testing

/// The code file's model: what it saves, when, and what it never does. Real
/// files in a temp vault, written through the real `Workspace`.
@MainActor
final class CodeBench {
    let root: URL
    let vault: BaseVault
    let workspace: Workspace

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-code-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        vault = BaseVault(root: root)
        workspace = Workspace(vault: vault)
    }

    func end() { try? FileManager.default.removeItem(at: root) }

    func url(_ path: String) -> URL { vault.url(forRelativePath: path) }

    func write(_ data: Data, _ path: String) throws {
        let url = url(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func write(_ text: String, _ path: String) throws { try write(Data(text.utf8), path) }

    func bytes(_ path: String) throws -> Data { try Data(contentsOf: url(path)) }

    /// A model on the file, as the pane makes it, with short waits.
    func model(_ path: String, language: CodeLanguage = .json, io: CodeIO? = nil) throws -> CodeFileModel {
        let url = url(path)
        let loaded = try CodeDisk.read(url)
        let relative = vault.relativePath(of: url)
        let model = CodeFileModel(
            name: url.lastPathComponent, language: language, loaded: loaded,
            onlyToLook: CodeDisk.onlyToLook(path: relative, url: url, hasWorkspace: true),
            io: io ?? relative.map { CodeIO.vault(workspace, path: $0, url: url) })
        model.saveDelay = .milliseconds(5)
        model.checkDelay = .milliseconds(5)
        model.returnDelay = .milliseconds(5)
        return model
    }

    /// Files other than the one named, beside it.
    func siblings(of path: String) throws -> [String] {
        let folder = url(path).deletingLastPathComponent()
        return try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0 != url(path).lastPathComponent }.sorted()
    }

    func inode(_ path: String) -> UInt64 {
        var info = stat()
        return lstat(url(path).path, &info) == 0 ? UInt64(info.st_ino) : 0
    }
}

/// What a test changes from inside a fake disk.
@MainActor
private final class Hand {
    var type: (String) -> Void = { _ in }
    /// It is the first time; or, for a full disk, it still is full.
    var isFirst = true
}

@MainActor
func codeUntil(_ what: String, _ condition: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(600)
    while ContinuousClock.now < end {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Waited too long: \(what)")
    throw CancellationError()
}

@MainActor
@Suite(.serialized) struct CodeModelTests {
    static let sample = "{\n  \"hosts\": [\"lk-dc-01\", \"lk-print-01\"],\n  \"open\": 18\n}\n"

    // MARK: - What is saved

    @Test func aFileLeftAloneIsNeverWritten() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        // A byte order mark, CRLF line ends and no last line break: all kept.
        let original = Data([0xEF, 0xBB, 0xBF] + Array("{\r\n  \"a\": 1\r\n}".utf8))
        try bench.write(original, "Work/a.json")
        let before = bench.inode("Work/a.json")
        let model = try bench.model("Work/a.json")
        #expect(model.text.hasPrefix("\u{FEFF}") && model.text.contains("\r\n"))
        await model.saveNow()
        await model.close()
        #expect(try bench.bytes("Work/a.json") == original)
        #expect(bench.inode("Work/a.json") == before)
    }

    @Test func whatIsTypedIsSavedExactlyAndNeverFormatted() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        let compact = "{\"a\":1,\"b\":[1,2,3]}"
        try bench.write(compact, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.typed("{\"a\":1,\"b\":[1,2,3,4]}")
        try await codeUntil("saved") { (try? bench.bytes("Work/a.json")) == Data("{\"a\":1,\"b\":[1,2,3,4]}".utf8) }
        // Still one line: saving never lays the text out.
        #expect(try String(decoding: bench.bytes("Work/a.json"), as: UTF8.self).contains("\n") == false)
        await model.close()
    }

    @Test func closingSavesWhatWaits() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.saveDelay = .seconds(3600)
        model.typed(Self.sample + "\n")
        #expect(try bench.bytes("Work/a.json") == Data(Self.sample.utf8))
        await model.close()
        #expect(try bench.bytes("Work/a.json") == Data((Self.sample + "\n").utf8))
    }

    @Test func aTextThatEqualsTheFileWritesNothing() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let before = bench.inode("Work/a.json")
        let model = try bench.model("Work/a.json")
        model.typed(Self.sample + "x")
        model.typed(Self.sample)
        await model.saveNow()
        #expect(bench.inode("Work/a.json") == before)
        await model.close()
    }

    @Test func aSaveThatFailsSaysSoAndKeepsTheText() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        struct Refused: Error {}
        let io = CodeIO(
            load: { try? CodeDisk.read(bench.url("Work/a.json")) },
            save: { _, _ in throw Refused() }, copy: { _ in throw Refused() })
        let model = try bench.model("Work/a.json", io: io)
        model.typed("changed")
        await model.saveNow()
        #expect(model.text == "changed")
        #expect(model.status?.contains("couldn’t save") == true)
        #expect(try bench.bytes("Work/a.json") == Data(Self.sample.utf8))
    }

    /// After a save that failed the person undoes what they typed.
    @Test func goingBackToTheSavedTextTakesTheComplaintAway() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write("[1]", "Work/a.json")
        struct Refused: Error {}
        var io = CodeIO.vault(bench.workspace, path: "Work/a.json", url: bench.url("Work/a.json"))
        io.save = { _, _ in throw Refused() }
        let model = try bench.model("Work/a.json", io: io)
        model.typed("[1, 2]")
        await model.saveNow()
        #expect(model.status?.contains("couldn’t save") == true)
        model.typed("[1]")
        await model.saveNow()
        #expect(!model.isDirty && model.status == nil)
        await model.close()
    }

    // MARK: - Another program

    /// The program that writes the file takes it away first, or has written
    /// half of it, and a save falls in that moment.
    @Test(arguments: [true, false]) func aFileThatIsBackInAMomentWasNotDeleted(isAway: Bool) async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let url = bench.url("Work/a.json"), hand = Hand()
        var io = CodeIO.vault(bench.workspace, path: "Work/a.json", url: url), wentOn: [String] = []
        let load = io.load
        io.load = {
            let found = await load()
            if hand.isFirst {
                hand.isFirst = false
                #expect(found == nil)
                try? bench.write("{\"theirs\": 2}", "Work/a.json")
            }
            return found
        }
        let model = try bench.model("Work/a.json", io: io)
        model.saveDelay = .seconds(3600)
        model.onGoesOn = { wentOn.append($0) }
        model.typed("{\"mine\": 1}")
        if isAway { try FileManager.default.removeItem(at: url) } else { try bench.write(Data([0x7B, 0xE2, 0x80]), "Work/a.json") }
        await model.saveNow()
        #expect(model.text == "{\"theirs\": 2}" && wentOn.isEmpty)
        #expect(try bench.bytes("Work/a.json") == Data("{\"theirs\": 2}".utf8))
        let copies = try bench.siblings(of: "Work/a.json")
        #expect(copies.count == 1)
        #expect(try bench.bytes("Work/" + (copies.first ?? "")) == Data("{\"mine\": 1}".utf8))
        #expect(model.status == "This file changed outside Context. Your version is saved as “\(copies.first ?? "")”.")
        await model.close()
    }

    @Test func aFileChangedUnderTypingKeepsBothVersions() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        var adopted: [String] = []
        model.onAdopt = { adopted.append($0) }
        model.saveDelay = .seconds(3600)
        model.typed("{\"mine\": 1}")
        try bench.write("{\"theirs\": 2}", "Work/a.json")
        await model.saveNow()
        // Theirs stays in the file and is shown; mine is in a file of its own.
        #expect(try bench.bytes("Work/a.json") == Data("{\"theirs\": 2}".utf8))
        #expect(adopted == ["{\"theirs\": 2}"] && model.text == "{\"theirs\": 2}")
        let copies = try bench.siblings(of: "Work/a.json")
        #expect(copies.count == 1)
        #expect(try Data(contentsOf: bench.url("Work").appendingPathComponent(copies[0])) == Data("{\"mine\": 1}".utf8))
        #expect(model.status?.contains("saved as") == true)
        await model.close()
    }

    @Test func aChangeOutsideIsFollowedWhenNothingIsTyped() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        var adopted: [String] = []
        model.onAdopt = { adopted.append($0) }
        try bench.write("[1, 2]", "Work/a.json")
        await model.refresh()
        #expect(adopted == ["[1, 2]"] && model.text == "[1, 2]")
        #expect(try bench.siblings(of: "Work/a.json").isEmpty)
        // Its own save is not news.
        model.typed("[1, 2, 3]")
        await model.saveNow()
        await model.refresh()
        #expect(adopted == ["[1, 2]"] && model.text == "[1, 2, 3]")
        #expect(try bench.siblings(of: "Work/a.json").isEmpty)
        await model.close()
    }

    @Test func aRefreshDuringASaveDoesNotMistakeItForAnotherProgram() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.saveDelay = .seconds(3600)
        for round in 0..<20 {
            model.typed(Self.sample + String(repeating: " ", count: round + 1))
            async let saved: Void = model.saveNow()
            async let refreshed: Bool = model.refresh()
            _ = await (saved, refreshed)
        }
        #expect(try bench.siblings(of: "Work/a.json").isEmpty)
        await model.close()
    }

    @Test func aFileThatWasDeletedKeepsTheTypedText() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.saveDelay = .seconds(3600)
        model.typed("{\"mine\": 1}")
        try FileManager.default.removeItem(at: bench.url("Work/a.json"))
        await model.saveNow()
        #expect(model.text == "{\"mine\": 1}")
        let found = try FileManager.default.contentsOfDirectory(atPath: bench.url("Work").path)
        #expect(found.count == 1 && found[0] != "a.json")
        #expect(try Data(contentsOf: bench.url("Work").appendingPathComponent(found[0])) == Data("{\"mine\": 1}".utf8))
        #expect(model.status?.contains("deleted or moved") == true)
    }

    // MARK: - Review fixes

    @Test func aDeletedFileGetsOneCopyAndTypingGoesOnThere() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.saveDelay = .seconds(3600)
        model.typed("{\"one\": 1}")
        try FileManager.default.removeItem(at: bench.url("Work/a.json"))
        await model.saveNow()
        for round in 2...6 {
            model.typed("{\"one\": \(round)}")
            await model.saveNow()
        }
        let found = try FileManager.default.contentsOfDirectory(atPath: bench.url("Work").path)
        #expect(found.count == 1, "\(found)")
        #expect(try Data(contentsOf: bench.url("Work").appendingPathComponent(found[0])) == Data("{\"one\": 6}".utf8))
        #expect(model.status?.contains("deleted or moved") == true)
        await model.close()
    }

    @Test func aFileChangedIntoNonTextIsNotCalledDeletedAndGetsOneCopy() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.saveDelay = .seconds(3600)
        model.typed("{\"mine\": 1}")
        try bench.write(Data([0xFF, 0xFE, 0x00, 0x80]), "Work/a.json")
        await model.saveNow()
        model.typed("{\"mine\": 2}")
        await model.saveNow()
        #expect(model.status?.contains("deleted") == false)
        #expect(model.status?.contains("can’t be shown") == true)
        let copies = try bench.siblings(of: "Work/a.json")
        #expect(copies.count == 1)
        #expect(try Data(contentsOf: bench.url("Work").appendingPathComponent(copies[0])) == Data("{\"mine\": 2}".utf8))
        // The other program's file is left as it is.
        #expect(try bench.bytes("Work/a.json") == Data([0xFF, 0xFE, 0x00, 0x80]))
        await model.close()
    }

    @Test func theCopyOfAFileWithNoEndingHasNoEnding() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write("#!/bin/sh\necho one\n", "Work/deploy")
        let model = try bench.model("Work/deploy", language: .json)
        model.saveDelay = .seconds(3600)
        model.typed("#!/bin/sh\necho mine\n")
        try bench.write("#!/bin/sh\necho theirs\n", "Work/deploy")
        await model.saveNow()
        let copies = try bench.siblings(of: "Work/deploy")
        #expect(copies == ["deploy (copy)"], "\(copies)")
        #expect(model.status?.contains(".excalidraw") == false)
        await model.close()
    }

    @Test func aMarkIsDroppedOnTheFirstKeyButAnEmptyReportCostsNoRepaint() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.saveDelay = .seconds(3600)
        var told = 0
        model.onReport = { told += 1 }
        model.typed(Self.sample + " ")
        model.typed(Self.sample + "  ")
        // The valid file has no marks, so a key tells nobody.
        #expect(told == 0)
        model.typed("{\"a\": 1,}")
        try await codeUntil("the check found the comma") { !model.report.isEmpty }
        let before = told
        model.typed("{\"a\": 1,} ")
        #expect(model.report.isEmpty && told == before + 1)
        await model.close()
    }

    @Test func whatIsTypedIsSavedWhenTheAppQuitsInsideTheDelay() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let center = NotificationCenter()
        let url = bench.url("Work/a.json")
        let loaded = try CodeDisk.read(url)
        let model = CodeFileModel(
            name: "a.json", language: .json, loaded: loaded, onlyToLook: nil,
            io: CodeIO.vault(bench.workspace, path: "Work/a.json", url: url), center: center)
        model.saveDelay = .seconds(3600)
        model.typed("{\"last\": \"keys\"}")
        #expect(try bench.bytes("Work/a.json") == Data(Self.sample.utf8))
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        // The notification is delivered on this thread before post returns.
        #expect(try bench.bytes("Work/a.json") == Data("{\"last\": \"keys\"}".utf8))
        #expect(!model.isDirty)
        // Going to the back saves too, a moment later.
        model.typed("{\"back\": 1}")
        center.post(name: NSApplication.didResignActiveNotification, object: nil)
        try await codeUntil("saved on resign") { (try? bench.bytes("Work/a.json")) == Data("{\"back\": 1}".utf8) }
        await model.close()
    }

    @Test func aFileChangedBeforeQuitIsNotOverwrittenByTheQuitSave() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.saveDelay = .seconds(3600)
        model.typed("{\"mine\": 1}")
        try bench.write("{\"theirs\": 2}", "Work/a.json")
        model.flushForQuit()
        #expect(try bench.bytes("Work/a.json") == Data("{\"theirs\": 2}".utf8))
        // What was typed is beside it, once, even when quitting is announced twice.
        model.flushForQuit()
        let folder = bench.url("Work/a.json").deletingLastPathComponent()
        let beside = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != "a.json" && $0.pathExtension == "json" }
        #expect(beside.count == 1)
        #expect(try beside.first.map { try Data(contentsOf: $0) } == Data("{\"mine\": 1}".utf8))
        await model.close()
    }

    /// Quitting while a save is under way: that save has written the file, but
    /// the model does not know it yet, and more was typed since.
    @Test func quittingDuringASaveKeepsTheLastKeys() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let url = bench.url("Work/a.json")
        let loaded = try CodeDisk.read(url)
        var io = CodeIO.vault(bench.workspace, path: "Work/a.json", url: url)
        let real = io.save
        let (written, tell) = AsyncStream<Void>.makeStream()
        let (letGo, release) = AsyncStream<Void>.makeStream()
        io.save = { data, version in
            let saved = try await real(data, version)
            tell.finish()
            for await _ in letGo {}
            return saved
        }
        let model = CodeFileModel(
            name: "a.json", language: .json, loaded: loaded, onlyToLook: nil, io: io, center: NotificationCenter())
        model.saveDelay = .seconds(3600)
        model.typed("{\"first\": 1}")
        let save = Task { await model.saveNow() }
        for await _ in written {}
        model.typed("{\"first\": 1, \"last\": 2}")
        model.flushForQuit()
        #expect(try bench.bytes("Work/a.json") == Data("{\"first\": 1, \"last\": 2}".utf8))
        release.finish()
        await save.value
        // The save that ended last was the older one: nothing goes back to it.
        #expect(!model.isDirty)
        await model.close()
        #expect(try bench.bytes("Work/a.json") == Data("{\"first\": 1, \"last\": 2}".utf8))
        #expect(try bench.siblings(of: "Work/a.json").isEmpty)
    }

    /// The page is gone and its save is under way when Context quits.
    @Test func quittingRightAfterClosingKeepsTheLastKeys() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let url = bench.url("Work/a.json"), center = NotificationCenter()
        var io = CodeIO.vault(bench.workspace, path: "Work/a.json", url: url)
        let real = io.save
        let (begun, tell) = AsyncStream<Void>.makeStream()
        let (letGo, release) = AsyncStream<Void>.makeStream()
        io.save = { data, version in
            tell.finish()
            for await _ in letGo {}
            return try await real(data, version)
        }
        let model = CodeFileModel(
            name: "a.json", language: .json, loaded: try CodeDisk.read(url), onlyToLook: nil, io: io, center: center)
        model.saveDelay = .seconds(3600)
        model.typed("{\"last\": \"keys\"}")
        let closing = Task { await model.close() }
        for await _ in begun {}
        center.post(name: NSApplication.willTerminateNotification, object: nil)
        #expect(try bench.bytes("Work/a.json") == Data("{\"last\": \"keys\"}".utf8))
        release.finish()
        await closing.value
        #expect(try bench.siblings(of: "Work/a.json").isEmpty)
    }

    // MARK: - Nothing typed is lost, and nobody else's version

    /// Keeping a version aside takes a moment, and typing goes on in it.
    @Test func whatIsTypedWhileAVersionIsKeptAsideIsKeptToo() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let url = bench.url("Work/a.json")
        var io = CodeIO.vault(bench.workspace, path: "Work/a.json", url: url)
        let copy = io.copy, load = io.load
        // A key falls while the copy is written, and one while the file is read.
        let hand = Hand()
        io.copy = { data in
            let made = try await copy(data)
            hand.type("{\"mine\": 12}")
            return made
        }
        io.load = {
            let found = await load()
            if hand.isFirst { hand.type("{\"mine\": 123}") }
            hand.isFirst = false
            return found
        }
        let model = CodeFileModel(
            name: "a.json", language: .json, loaded: try CodeDisk.read(url), onlyToLook: nil, io: io, center: NotificationCenter())
        hand.type = { [weak model] in model?.typed($0) }
        model.saveDelay = .seconds(3600)
        model.typed("{\"mine\": 1}")
        try bench.write("{\"theirs\": 2}", "Work/a.json")
        await model.saveNow()
        #expect(model.text == "{\"theirs\": 2}")
        #expect(try bench.bytes("Work/a.json") == Data("{\"theirs\": 2}".utf8))
        let copies = try bench.siblings(of: "Work/a.json")
        #expect(copies.count == 1)
        #expect(try bench.bytes("Work/" + (copies.first ?? "")) == Data("{\"mine\": 123}".utf8))
        await model.close()
    }

    @Test func theOtherSpellingOfALetterIsAChangeToo() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write("[\"caf\u{E9}\"]", "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.typed("[\"cafe\u{301}\"]")
        await model.saveNow()
        #expect(try bench.bytes("Work/a.json") == Data("[\"cafe\u{301}\"]".utf8))
        // And one from outside is shown.
        var adopted: [String] = []
        model.onAdopt = { adopted.append($0) }
        try bench.write("[\"caf\u{E9}\"]", "Work/a.json")
        await model.refresh()
        #expect(adopted.map { Data($0.utf8) } == [Data("[\"caf\u{E9}\"]".utf8)])
        await model.close()
    }

    /// Undo after the file was deleted: the text is again what was first put
    /// in the copy, and the copy has to follow.
    @Test func goingBackToAnEarlierTextInTheCopyIsSaved() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.saveDelay = .seconds(3600)
        model.typed("{\"one\": 1}")
        try FileManager.default.removeItem(at: bench.url("Work/a.json"))
        await model.saveNow()
        model.typed("{\"two\": 2}")
        await model.saveNow()
        model.typed("{\"one\": 1}")
        await model.saveNow()
        let copy = try #require(try bench.siblings(of: "Work/a.json").first)
        #expect(try bench.bytes("Work/" + copy) == Data("{\"one\": 1}".utf8))
        await model.close()
    }

    /// The same after another program's version was taken in: typing the words
    /// that are in the copy again is typing them in this file.
    @Test func wordsKeptAsideCanBeTypedAgain() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.saveDelay = .seconds(3600)
        model.typed("{\"mine\": 1}")
        try bench.write("{\"theirs\": 2}", "Work/a.json")
        await model.saveNow()
        model.typed("{\"mine\": 1}")
        await model.saveNow()
        #expect(try bench.bytes("Work/a.json") == Data("{\"mine\": 1}".utf8))
        // The sentence about the change is still there to be read.
        #expect(model.status?.contains("saved as") == true)
        await model.close()
    }

    /// While an input method is composing the page can't show another text.
    @Test func aChangeOutsideWaitsForABusyPageAndIsNotOverwritten() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.saveDelay = .seconds(3600)
        var isBusy = true, adopted: [String] = []
        model.isPageBusy = { isBusy }
        model.onAdopt = { adopted.append($0) }
        try bench.write("{\"theirs\": 2}", "Work/a.json")
        await model.refresh()
        #expect(adopted.isEmpty && model.text == Self.sample)
        // More is typed and saved before the page is free.
        model.typed("{\"mine\": 1}")
        await model.saveNow()
        model.typed("{\"mine\": 12}")
        await model.saveNow()
        #expect(adopted.isEmpty && model.text == "{\"mine\": 12}")
        isBusy = false
        model.pageIsFree()
        try await codeUntil("their version shows") { model.text == "{\"theirs\": 2}" }
        #expect(adopted == ["{\"theirs\": 2}"])
        #expect(try bench.bytes("Work/a.json") == Data("{\"theirs\": 2}".utf8))
        let copies = try bench.siblings(of: "Work/a.json")
        #expect(copies.count == 1)
        #expect(try bench.bytes("Work/" + (copies.first ?? "")) == Data("{\"mine\": 12}".utf8))
        await model.close()
    }

    @Test func aPageThatClosesHandsOverWhatItHoldsBack() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.takePage = { [weak model] in model?.typed("{\"composed\": \"か\"}") }
        await model.close()
        #expect(try bench.bytes("Work/a.json") == Data("{\"composed\": \"か\"}".utf8))
    }

    @Test func aClosedFileThatCannotBeSavedGoesBesideItOrIsTriedAgain() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let url = bench.url("Work/a.json")
        struct Refused: Error {}
        // Only this file won't take it.
        var io = CodeIO.vault(bench.workspace, path: "Work/a.json", url: url)
        let copy = io.copy, save = io.save
        io.save = { _, _ in throw Refused() }
        var model = CodeFileModel(name: "a.json", language: .json, loaded: try CodeDisk.read(url), onlyToLook: nil, io: io, center: NotificationCenter())
        model.typed("{\"mine\": 1}")
        await model.close()
        let beside = try #require(try bench.siblings(of: "Work/a.json").first)
        #expect(try bench.bytes("Work/" + beside) == Data("{\"mine\": 1}".utf8))
        // The whole disk refuses for a while.
        let disk = Hand()
        io.save = { data, version in if disk.isFirst { throw Refused() }; return try await save(data, version) }
        io.copy = { data in if disk.isFirst { throw Refused() }; return try await copy(data) }
        model = CodeFileModel(name: "a.json", language: .json, loaded: try CodeDisk.read(url), onlyToLook: nil, io: io, center: NotificationCenter())
        model.retryDelay = .milliseconds(5)
        model.typed("{\"mine\": 2}")
        await model.close()
        #expect(try bench.bytes("Work/a.json") == Data(Self.sample.utf8))
        disk.isFirst = false
        try await codeUntil("saved in the end") { (try? bench.bytes("Work/a.json")) == Data("{\"mine\": 2}".utf8) }
    }

    @Test func aFileThatCanOnlyBeLookedAtIsStillFollowed() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let url = bench.url("Work/a.json")
        let model = CodeFileModel(
            name: "a.json", language: .json, loaded: try CodeDisk.read(url), onlyToLook: "Only to look.", io: nil,
            load: { await CodeIO.read(url) })
        try bench.write("[1, 2]", "Work/a.json")
        await model.refresh()
        #expect(model.text == "[1, 2]" && model.isEditable == false && model.status == "Only to look.")
        await model.close()
    }

    // MARK: - Only to look

    @Test func aLockedFileIsOnlyLookedAt() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: bench.url("Work/a.json").path)
        let model = try bench.model("Work/a.json")
        #expect(model.isEditable == false && model.onlyToLook?.contains("locked") == true && model.status == model.onlyToLook)
        #expect(model.canFormat == false)
        model.typed("changed")
        await model.saveNow()
        #expect(try bench.bytes("Work/a.json") == Data(Self.sample.utf8))
    }

    @Test func theRulesForWhatMayBeEdited() throws {
        let url = URL(fileURLWithPath: "/nonexistent/a.json")
        #expect(CodeDisk.onlyToLook(path: "Work/a.json", url: url, hasWorkspace: false)?.contains("linked vault") == true)
        #expect(CodeDisk.onlyToLook(path: nil, url: url, hasWorkspace: true)?.contains("linked vault") == true)
        #expect(CodeDisk.onlyToLook(path: ".context/a.json", url: url, hasWorkspace: true)?.contains("hidden folder") == true)
        #expect(CodeDisk.onlyToLook(path: "Work/.cache/a.json", url: url, hasWorkspace: true)?.contains("hidden folder") == true)
        // A file that is not there is not writable.
        #expect(CodeDisk.onlyToLook(path: "Work/a.json", url: url, hasWorkspace: true)?.contains("locked") == true)
    }

    // MARK: - Reading

    @Test func readingStopsAtTheLimitAndAtWhatIsNotText() throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Data(repeating: UInt8(ascii: "a"), count: 1000), "Work/exact.json")
        try bench.write(Data(repeating: UInt8(ascii: "a"), count: 1001), "Work/over.json")
        #expect(try CodeDisk.read(bench.url("Work/exact.json"), limit: 1000).text.count == 1000)
        #expect(throws: CodeDisk.Failure.tooLarge) { try CodeDisk.read(bench.url("Work/over.json"), limit: 1000) }
        // Bytes that are not UTF-8 would change when saved.
        try bench.write(Data([0x7B, 0xFF, 0xFE, 0x7D]), "Work/latin.json")
        #expect(throws: CodeDisk.Failure.notText) { try CodeDisk.read(bench.url("Work/latin.json")) }
        #expect(throws: CodeDisk.Failure.unreadable) { try CodeDisk.read(bench.url("Work")) }
        #expect(throws: CodeDisk.Failure.unreadable) { try CodeDisk.read(bench.url("Work/missing.json")) }
        // A link is not followed.
        try FileManager.default.createSymbolicLink(at: bench.url("Work/link.json"), withDestinationURL: bench.url("Work/exact.json"))
        #expect(throws: CodeDisk.Failure.unreadable) { try CodeDisk.read(bench.url("Work/link.json")) }
        #expect(CodeDisk.maximumBytes >= 1_048_576)
    }

    // MARK: - The check and Format

    @Test func theCheckRunsAfterAPauseAndIsForgottenWhileTyping() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        await model.checkNow()
        #expect(model.report.isEmpty)
        model.typed("{\n  \"a\": 1\n  \"b\": 2\n}")
        #expect(model.report.isEmpty) // an old answer never stands for new text
        try await codeUntil("the check") { model.report.error != nil }
        #expect(model.report.error?.line == 2 && model.report.summary == "1 problem")
        model.typed("{\n  \"a\": 1,\n  \"b\": 2\n}")
        try await codeUntil("the check clears") { model.report.isEmpty }
        await model.close()
    }

    @Test func aSlowCheckNeverLandsOnNewerText() async throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write(Self.sample, "Work/a.json")
        let model = try bench.model("Work/a.json")
        model.checkDelay = .milliseconds(1)
        for round in 0..<30 { model.typed(round % 2 == 0 ? "[1 2]" : "[1, 2]") }
        try await Task.sleep(for: .milliseconds(200))
        // The last text is valid, so whatever arrived says so.
        #expect(model.text == "[1, 2]")
        try await codeUntil("settled") { model.report.isEmpty }
        await model.close()
    }

    @Test func formatLaysOutValidJSONAndRefusesBrokenJSON() throws {
        let bench = try CodeBench()
        defer { bench.end() }
        try bench.write("{\"a\":1,\"b\":[1,2]}", "Work/a.json")
        let model = try bench.model("Work/a.json")
        guard case .text(let laid) = model.formatted() else { Issue.record("expected text"); return }
        #expect(laid == (try JSONFormat.format("{\"a\":1,\"b\":[1,2]}")))
        // What Foundation reads from both is the same.
        let a = try JSONSerialization.jsonObject(with: Data("{\"a\":1,\"b\":[1,2]}".utf8)) as? NSDictionary
        let b = try JSONSerialization.jsonObject(with: Data(laid.utf8)) as? NSDictionary
        #expect(a != nil && a == b)
        model.typed("{\"a\":1 \"b\":2}")
        if case .refused(let why) = model.formatted() { #expect(why.contains("comma")) } else { Issue.record("expected a refusal") }
        // Other languages have no Format.
        let other = try bench.model("Work/a.json", language: .python)
        #expect(other.formatted() == .unavailable && other.canFormat == false)
    }

    @Test func ourCheckAgreesWithFoundationOnDamagedFiles() throws {
        // A sample, with one character taken out at 400 places. When ours finds
        // nothing wrong, Foundation must read it too.
        let valid = (0..<12).map { "{\"host\": \"lk-\($0)\", \"ports\": [22, 443], \"seen\": \($0).5, \"on\": true, \"x\": null}" }
        let text = "[\n  " + valid.joined(separator: ",\n  ") + "\n]\n"
        let units = Array(text.utf16)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33)
        }
        var rejected = 0, confirmed = 0
        for _ in 0..<400 {
            var copy = units
            copy.remove(at: next() % copy.count)
            let damaged = String(decoding: copy, as: UTF16.self)
            let ours = JSONCheck(damaged).error
            let theirs = (try? JSONSerialization.jsonObject(with: Data(damaged.utf8), options: .fragmentsAllowed)) != nil
            if ours == nil { #expect(theirs, "\(damaged.prefix(80))") } else {
                rejected += 1
                if !theirs { confirmed += 1 }
            }
        }
        #expect(rejected > 30)
        // And the other way: what ours calls broken, Foundation refuses too.
        #expect(confirmed == rejected, "ours refused \(rejected - confirmed) texts Foundation reads")
    }
}
