import Foundation
import QuickLookUI
@testable import ContextApp
import Testing

@MainActor
@Suite struct QuickLookPaneTests {
    @Test(arguments: [
        (true, "Word", "Open in Word"),
        (true, nil, "Open in Word"),
        (false, "Preview", "Open in Preview"),
        (false, "", "Open Externally"),
        (false, nil, "Open Externally"),
    ])
    func buttonTitles(isWord: Bool, defaultAppName: String?, expected: String) {
        #expect(QuickLookPane.title(isWord: isWord, defaultAppName: defaultAppName) == expected)
    }

    @Test func paneCarriesURLTitleAndClosureWithoutAWindow() {
        let url = URL(fileURLWithPath: "/tmp/report.docx")
        var opened: [URL] = []
        let pane = QuickLookPane(
            url: url,
            externalButtonTitle: QuickLookPane.title(isWord: true, defaultAppName: nil),
            onOpenExternally: { opened.append(url) })
        #expect(pane.url == url)
        #expect(pane.externalButtonTitle == "Open in Word")
        #expect(opened.isEmpty)
        pane.onOpenExternally()
        #expect(opened == [url])
    }

    @Test func representableShowsTheGivenURL() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ctx-quicklook-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("notes.bin")
        try Data([0, 1, 2]).write(to: url)

        let view = QuickLookRepresentable.makeView(url: url)
        #expect(view is QLPreviewView)
        #expect((view.previewItem as? NSURL) == url as NSURL)

        let other = folder.appendingPathComponent("other.docx")
        try Data("hello".utf8).write(to: other)
        QuickLookRepresentable.setItem(url, on: view)
        #expect((view.previewItem as? NSURL) == url as NSURL)

        QuickLookRepresentable.setItem(other, on: view)
        #expect((view.previewItem as? NSURL) == other as NSURL)

        // Building and pointing the preview at a file writes nothing beside it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
            == ["notes.bin", "other.docx"])
    }
}
