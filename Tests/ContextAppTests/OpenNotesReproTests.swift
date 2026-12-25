import AppKit
@testable import ContextApp
import ContextStore
import ContextVault
import Foundation
import Testing

/// The two faults a reviewer found, through nothing but the workspace and
/// the keyboard: a change under an open editor, and one more key.
@MainActor
@Suite(.serialized) struct OpenNotesReproTests {
    @Test func aKeyInTheOverlayDoesNotPutTheOldTextBack() throws {
        let desk = try Desk("alpha bravo1")
        defer { desk.close() }
        let tv = try desk.overlayView()
        try desk.keepAIEdit(find: "alpha", replace: "OMEGA")
        #expect(try desk.file() == "OMEGA bravo1")
        desk.type("2", into: tv)
        desk.controller.flushNow()
        #expect(try desk.file() == "OMEGA bravo12")
        #expect(tv.string == "OMEGA bravo12")
    }

    @Test func aKeyInTheLibraryDoesNotPutTheOldTextBack() throws {
        let desk = try Desk("alpha bravo1")
        defer { desk.close() }
        let tv = try desk.libraryView()
        desk.type("2", into: tv)
        try desk.keepAIEdit(find: "alpha", replace: "OMEGA")
        desk.type("3", into: tv)
        desk.model.saveNow()
        desk.time.pass(0.6)
        #expect(try desk.file() == "OMEGA bravo123")
        #expect(tv.string == "OMEGA bravo123")
    }
}
