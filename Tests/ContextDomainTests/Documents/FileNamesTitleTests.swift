import ContextDomain
import Testing

@Suite struct FileNamesTitleTests {
    @Test func onlyABoardGoesWithoutItsEnding() {
        for (file, shown) in [
            ("Larkspur network.excalidraw", "Larkspur network"), ("Plan.excalidraw.md", "Plan"), ("Plan.EXCALIDRAW", "Plan"),
            ("v1.2 plan.excalidraw", "v1.2 plan"), ("Statement of work.pdf", "Statement of work.pdf"), ("check-hosts.ts", "check-hosts.ts"),
            ("hosts.sqlite", "hosts.sqlite"), ("notes about excalidraw.md", "notes about excalidraw.md"),
            // Called nothing else: a title is never empty.
            (".excalidraw", ".excalidraw"), (".excalidraw.md", ".excalidraw.md"), ("", ""),
        ] {
            #expect(FileNames.shown(file) == shown)
            #expect(FileNames.isBoard(file) == (file != shown))
        }
    }

    @Test func twinsAreTheOthersThatWouldShowTheSame() {
        let folder = ["Plan.excalidraw", "Plan.excalidraw.md", "Plan.md", "Plan v2.excalidraw", "Net.excalidraw", "Plan.pdf"]
        #expect(FileNames.twins(of: "Plan.excalidraw", among: folder) == ["Plan.excalidraw.md"])
        #expect(FileNames.twins(of: "Plan.excalidraw.md", among: folder) == ["Plan.excalidraw"])
        #expect(FileNames.twins(of: "Net.excalidraw", among: folder).isEmpty)
        #expect(FileNames.twins(of: "Plan.pdf", among: folder).isEmpty)
    }
}
