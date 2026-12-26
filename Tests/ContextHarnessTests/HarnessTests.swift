import CryptoKit
import ContextDomain
import ContextHarness
import ContextStore
import ContextVault
import Foundation
import Testing

func makeWorkspace() -> Workspace {
    Workspace(vault: BaseVault(root: FileManager.default.temporaryDirectory
        .appendingPathComponent("ctx-harness-\(UUID().uuidString)", isDirectory: true)))
}

/// A linked Obsidian vault in a temp folder with one note.
func linkedVault() throws -> ObsidianConnector {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-linked-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try "---\nstatus: draft\n---\nThe API uses bearer tokens.\n".write(
        to: root.appendingPathComponent("Auth.md"), atomically: true, encoding: .utf8
    )
    return ObsidianConnector(id: "obs", displayName: "Notes", root: root)
}

@Suite struct ProjectCommandTests {
    @Test func documentsAndReferencesAreProjectData() throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Alpha"))
        let p = ws.project("Alpha")
        let src = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-src-\(UUID().uuidString).md")
        try "spec".write(to: src, atomically: true, encoding: .utf8)
        try ws.apply(.addDocument(project: "Alpha", file: src))
        try ws.apply(.addDocument(project: "Alpha", file: src))
        #expect(p.documents().map(\.lastPathComponent).sorted() == [src.lastPathComponent, src.deletingPathExtension().lastPathComponent + " 2.md"].sorted())
        #expect(FileManager.default.fileExists(atPath: src.path), "the original is copied, not moved")

        let ref = ProjectReference(ref: VaultNoteRef(vaultID: "obs", noteID: "Auth.md"), title: "Auth")
        try ws.apply(.attachReference(project: "Alpha", ref))
        try ws.apply(.attachReference(project: "Alpha", ref))
        try ws.apply(.setHarness(project: "Alpha", .claudeCode, enabled: true))
        try ws.apply(.setRouterSync(project: "Alpha", enabled: true))
        var m = p.manifest()
        #expect(m.references.map(\.title) == ["Auth"], "attaching twice keeps one")
        #expect(m.harnesses == [.claudeCode])
        #expect(m.routerSync)

        try ws.apply(.detachReference(project: "Alpha", ref.ref))
        try ws.apply(.setHarness(project: "Alpha", .claudeCode, enabled: false))
        try ws.apply(.removeDocument(project: "Alpha", fileName: src.lastPathComponent))
        m = p.manifest()
        #expect(m.references.isEmpty && m.harnesses.isEmpty)
        #expect(p.documents().count == 1)
        #expect(throws: WorkspaceError.noSuchDocument) { try ws.apply(.removeDocument(project: "Alpha", fileName: "../context.md")) }
        #expect(throws: WorkspaceError.noSuchProject) { try ws.apply(.setRouterSync(project: "Nope", enabled: true)) }
    }
}

@Suite struct AssemblerTests {
    @Test func assemblesLiveContextDocsAndReferencesInOrder() async throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Alpha"))
        let p = ws.project("Alpha")
        try "---\nproject: alpha\n---\nUse Swift 6.\n".write(to: p.contextFile, atomically: true, encoding: .utf8)
        try "---\nkind: spec\n---\nThe spec body.\n".write(to: p.docs.appendingPathComponent("Spec.md"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50]).write(to: p.docs.appendingPathComponent("diagram.png"))
        let linked = try linkedVault()
        try ws.apply(.attachReference(project: "Alpha", ProjectReference(ref: VaultNoteRef(vaultID: "obs", noteID: "Auth.md"), title: "Auth")))

        let out = await ContextAssembler().assemble(p, connectors: ["obs": linked])
        #expect(out.text.hasPrefix("# Alpha\n\nUse Swift 6.\n"))
        #expect(!out.text.contains("project: alpha"), "frontmatter is metadata, not context")
        #expect(!out.text.contains("kind: spec"))
        #expect(out.text.contains("## Spec\n\nThe spec body."))
        #expect(out.text.contains("_Attached file: diagram.png (not text, not included)._"))
        #expect(out.text.contains("## Auth (Notes)\n\nThe API uses bearer tokens."))
        #expect(out.sources == ["Live context", "diagram", "Spec", "Auth (Notes)"])
        #expect(out.warnings.isEmpty)
    }

    @Test func missingSourcesBecomeWarningsNotFailures() async throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Beta"))
        let p = ws.project("Beta")
        try "".write(to: p.contextFile, atomically: true, encoding: .utf8)
        try ws.apply(.attachReference(project: "Beta", ProjectReference(ref: VaultNoteRef(vaultID: "gone", noteID: "x.md"), title: "Old")))
        try ws.apply(.attachReference(project: "Beta", ProjectReference(ref: VaultNoteRef(vaultID: "obs", noteID: "Missing.md"), title: "Missing")))
        let out = await ContextAssembler().assemble(p, connectors: ["obs": try linkedVault()])
        #expect(out.text == "# Beta\n\n")
        #expect(out.warnings.count == 3)
        #expect(out.warnings.contains { $0.contains("isn't linked") })
        #expect(out.warnings.contains { $0.contains("no longer exists") })
    }

    /// ADR-0003: a companion can keep a file from AIs, whole or in parts.
    @Test func companionsDecideWhatEnters() async throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Alpha"))
        let p = ws.project("Alpha"), doc = p.docs.appendingPathComponent("Fees.md")
        let page = "Kept words.\n\nHELD_BACK words.\n\nMore kept words.\n"
        func put(_ text: String, _ url: URL) throws { try Data(text.utf8).write(to: url) }
        func hash(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
        func companion(_ file: URL, _ hash: String, _ leaveOut: String = "", _ body: String = "") -> String {
            "---\nsource: \(file.lastPathComponent)\nsource_hash: \(hash)\n\(leaveOut)---\n\(body)"
        }
        let nowhere = String(repeating: "0", count: 64)
        for file in [doc, p.contextFile] {
            let place = URL(fileURLWithPath: file.path + ".md")
            try put("Live.\n", p.contextFile)
            try put(page, file)
            let ids = try await DocumentRegistry.standard.open(file).passagesForPerson.filter { $0.text.contains("HELD_BACK") }.map(\.id)
            let marks = "leave_out: [\"\(try #require(ids.first))\"]\n"

            for blocked in ["#private\n", companion(file, hash(page), "", "#private\n"), companion(file, nowhere, marks),
                            companion(file, hash(page), "leave_out: [\"no-such\"]\n"), "---\nsource_hash: 12\n---\n"] {
                try put(blocked, place)
                let out = await ContextAssembler().assemble(p)
                #expect(!out.text.contains("ept words") && !out.text.contains("HELD_BACK"), "\(blocked)")
                #expect(!out.text.contains("source_hash"))
                // In `docs`, a private companion is a private document itself.
                #expect(out.privateNotesLeftOut == (file == doc && blocked.contains("#private") ? 2 : 1), "\(blocked)")
            }

            try put(companion(file, hash(page), marks, "ABOUT_IT\n"), place)
            let parts = await ContextAssembler().assemble(p)
            #expect(parts.text.contains("Kept words.") && parts.text.contains("More kept words."))
            #expect(!parts.text.contains("HELD_BACK") && !parts.text.contains("ABOUT_IT"))
            #expect(parts.privateNotesLeftOut == 0)

            try put(companion(file, hash(page), "", "ABOUT_IT\n"), place)
            let whole = await ContextAssembler().assemble(p)
            #expect(whole.text.contains("HELD_BACK") && !whole.text.contains("ABOUT_IT"))

            // Renamed, and the companion stayed behind.
            try put(companion(file, hash(page), marks), file.deletingLastPathComponent().appendingPathComponent("Old name.md.md"))
            try FileManager.default.removeItem(at: place)
            let moved = await ContextAssembler().assemble(p)
            #expect(!moved.text.contains("HELD_BACK") && moved.privateNotesLeftOut == 1)
            // Renamed, and its hash stands past the 64 KB scan head.
            let pad = String(repeating: "x", count: 70_000)
            try put("---\nsource: Old name.md\n# \(pad)\nsource_hash: \(hash(page))\n\(marks)---\n",
                    file.deletingLastPathComponent().appendingPathComponent("Old name.md.md"))
            let movedPadded = await ContextAssembler().assemble(p)
            #expect(!movedPadded.text.contains("HELD_BACK") && movedPadded.privateNotesLeftOut == 1)
            try FileManager.default.removeItem(at: file.deletingLastPathComponent().appendingPathComponent("Old name.md.md"))
            try FileManager.default.removeItem(at: file)
        }
    }

    @Test func aPrivateCompanionHidesTheNameOfAnAttachment() async throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Alpha"))
        let p = ws.project("Alpha"), file = p.docs.appendingPathComponent("Offer.pdf"), bytes = Data("%PDF-made-up".utf8)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try Data("Live.\n".utf8).write(to: p.contextFile)
        try bytes.write(to: file)
        func put(_ text: String?, _ name: String) async throws -> AssembledContext {
            let url = p.docs.appendingPathComponent(name)
            defer { try? FileManager.default.removeItem(at: url) }
            try text.map { try Data($0.utf8).write(to: url) }
            return await ContextAssembler().assemble(p)
        }
        for (text, name) in [("#private\n", "Offer.pdf.md"), ("---\nsource_hash: 12\n---\n", "Offer.pdf.md"),
                             ("---\nsource: Old.pdf\nsource_hash: \(hash)\n---\n#private\n", "Old.pdf.md"),
                             ("---\nsource: Offer.pdf\nsource_hash: \(String(repeating: "0", count: 64))\nleave_out: [\"p1\"]\n---\n", "Offer.pdf.md")] {
            let out = try await put(text, name)
            #expect(!out.text.contains("Offer") && !out.sources.contains("Offer") && out.privateNotesLeftOut == (text.contains("#private") ? 2 : 1), "\(name)")
        }
        let other = "---\nsource: Old.pdf\nsource_hash: \(String(repeating: "0", count: 64))\n---\n"
        for (text, name) in [(nil, "none"), (other, "Old.pdf.md")] {
            let out = try await put(text, name)
            #expect(out.text.contains("Offer.pdf") && out.privateNotesLeftOut == 0, "\(name)")
        }
    }

    /// The copy would have no companion.
    @Test func aFileKeptFromAIsIsNotCopiedIntoAProject() throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Alpha"))
        let p = ws.project("Alpha"), file = ws.vault.root.appendingPathComponent("Files/Offer.txt")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("words".utf8).write(to: file)
        let place = URL(fileURLWithPath: file.path + ".md")
        try Data("#private\n".utf8).write(to: place)
        #expect(throws: WorkspaceError.leftOutForAI) { try ws.apply(.addDocument(project: "Alpha", file: file)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: p.docs.path).isEmpty)
        try Data("my words\n".utf8).write(to: place)
        try ws.apply(.addDocument(project: "Alpha", file: file))
        #expect(p.documents().map(\.lastPathComponent) == ["Offer.txt"])
    }

    /// A project nobody has written in is empty, not "1 private note left out".
    @Test func missingLiveContextIsEmptyNotPrivate() async throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "New"))
        let p = ws.project("New")
        try? FileManager.default.removeItem(at: p.contextFile)
        let out = await ContextAssembler().assemble(p)
        #expect(out.privateNotesLeftOut == 0)
        #expect(out.warnings == [ContextAssembler.emptyLiveContext])
    }

    @Test func privateLiveDocsAndLinkedNotesNeverEnterAndCountOnlyInWarnings() async throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Alpha"))
        let p = ws.project("Alpha")
        try "SECRET_LIVE #private\n".write(to: p.contextFile, atomically: true, encoding: .utf8)
        try "PUBLIC_DOC\n".write(to: p.docs.appendingPathComponent("Public.md"), atomically: true, encoding: .utf8)
        try "---\nprivate: true\n---\nSECRET_DOC\n".write(to: p.docs.appendingPathComponent("SecretDoc.md"), atomically: true, encoding: .utf8)
        let linkedRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-linked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: linkedRoot, withIntermediateDirectories: true)
        try "Linked public.\n".write(to: linkedRoot.appendingPathComponent("PubLink.md"), atomically: true, encoding: .utf8)
        try "SECRET_LINKED #private\n".write(to: linkedRoot.appendingPathComponent("SecLink.md"), atomically: true, encoding: .utf8)
        let linked = ObsidianConnector(id: "obs", displayName: "Notes", root: linkedRoot)
        try ws.apply(.attachReference(project: "Alpha", ProjectReference(ref: VaultNoteRef(vaultID: "obs", noteID: "PubLink.md"), title: "PubLink")))
        try ws.apply(.attachReference(project: "Alpha", ProjectReference(ref: VaultNoteRef(vaultID: "obs", noteID: "SecLink.md"), title: "SecLink")))

        let out = await ContextAssembler().assemble(p, connectors: ["obs": linked])
        #expect(!out.text.contains("SECRET_LIVE"))
        #expect(!out.text.contains("SECRET_DOC"))
        #expect(!out.text.contains("SECRET_LINKED"))
        #expect(!out.text.contains("## SecretDoc"))
        #expect(!out.text.contains("SecLink"))
        #expect(out.text.contains("PUBLIC_DOC"))
        #expect(out.text.contains("Linked public."))
        #expect(!out.sources.contains("SecretDoc"))
        #expect(!out.sources.contains("Live context"))
        #expect(out.warnings == ["3 private notes left out."])
    }

    /// A Client data pack goes to an AI on its list. A file or a copy, which
    /// any AI may read, names nobody, so it never has one.
    @Test func aClientDataPackEntersOnlyForAnAIOnItsList() async throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Mill"))
        let p = ws.project("Mill"), kit = "---\ntype: pack\nclient_data: true\nallowed_ais: [\"helper\"]\n---\nKIT_BODY\n"
        let linked = try linkedVault()
        var note = try await linked.read(VaultNoteRef(vaultID: "obs", noteID: "Auth.md"))
        note.document = MarkdownDocument(parsing: kit)
        _ = try await linked.write(note)
        try ws.apply(.attachReference(project: "Mill", ProjectReference(ref: VaultNoteRef(vaultID: "obs", noteID: "Auth.md"), title: "Auth")))
        for file in [p.contextFile, p.docs.appendingPathComponent("Kit.md"), p.docs.appendingPathComponent("kit.yaml")] { try Data(kit.utf8).write(to: file) }
        for ai in [nil, "other"] as [String?] {
            let out = await ContextAssembler().assemble(p, for: ai, connectors: ["obs": linked])
            #expect(!out.text.contains("KIT_BODY") && !out.text.contains("kit") && !out.text.contains("Kit") && !out.text.contains("Auth"))
            #expect(out.privateNotesLeftOut == 4 && out.warnings == ["4 private notes left out."])
        }
        let listed = await ContextAssembler().assemble(p, for: "helper", connectors: ["obs": linked])
        #expect(listed.text.components(separatedBy: "KIT_BODY").count == 4 && listed.text.contains("kit.yaml") && listed.privateNotesLeftOut == 0)
    }

    @Test func privateNotesAreLeftOutBeforeTheBudget() async throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Alpha"))
        let p = ws.project("Alpha")
        try "Keep me.\n".write(to: p.contextFile, atomically: true, encoding: .utf8)
        try ("SECRET_BIG #private\n" + String(repeating: "s", count: 500)).write(to: p.docs.appendingPathComponent("Big.md"), atomically: true, encoding: .utf8)
        try "AFTER_PRIVATE\n".write(to: p.docs.appendingPathComponent("After.md"), atomically: true, encoding: .utf8)
        let out = await ContextAssembler(budget: 200).assemble(p)
        #expect(!out.text.contains("SECRET_BIG"))
        #expect(out.text.contains("AFTER_PRIVATE"))
        #expect(!out.truncated)
        #expect(out.warnings == ["1 private note left out."])
    }

    @Test func unreadableTextDocIsLeftOutAsPrivate() async throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Alpha"))
        let p = ws.project("Alpha")
        try "Keep me.\n".write(to: p.contextFile, atomically: true, encoding: .utf8)
        try Data([0xFF, 0xFE, 0x00, 0x01]).write(to: p.docs.appendingPathComponent("Binary.md"))
        let out = await ContextAssembler().assemble(p)
        #expect(out.text.contains("Keep me."))
        #expect(!out.sources.contains("Binary"))
        #expect(out.warnings == ["1 private note left out."])
    }

    @Test func budgetKeepsLiveContextAndDropsTrailingDocs() async throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Gamma"))
        let p = ws.project("Gamma")
        try "Keep me.\n".write(to: p.contextFile, atomically: true, encoding: .utf8)
        try String(repeating: "a", count: 300).write(to: p.docs.appendingPathComponent("A.md"), atomically: true, encoding: .utf8)
        try String(repeating: "b", count: 300).write(to: p.docs.appendingPathComponent("B.md"), atomically: true, encoding: .utf8)
        let out = await ContextAssembler(budget: 400).assemble(p)
        #expect(out.text.contains("Keep me."))
        #expect(out.text.contains("## A"))
        #expect(!out.text.contains("## B"))
        #expect(out.truncated)
    }
}

@Suite struct DeliveryTests {
    func context(_ text: String = "# Alpha\n\nctx\n") -> AssembledContext {
        AssembledContext(project: "Alpha", text: text, sources: [], warnings: [], truncated: false)
    }

    @Test func fileIsWrittenOnlyWhenItChanges() throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Alpha"))
        let p = ws.project("Alpha")
        let delivery = ContextDelivery(log: DeliveryLog(fileURL: ws.vault.state.appendingPathComponent("deliveries.jsonl")))
        #expect(try delivery.writeFile(context(), for: p))
        #expect(try String(contentsOf: p.output, encoding: .utf8) == "# Alpha\n\nctx\n")
        #expect(try !delivery.writeFile(context(), for: p), "same text, no rewrite")
        #expect(try delivery.writeFile(context("# Alpha\n\nnew\n"), for: p))
        #expect(p.output.path.contains("/.context/projects/Alpha.md"))
    }

    @Test func keptCurrentFileIsRewrittenWithoutANoteThatBecamePrivate() async throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Alpha"))
        let p = ws.project("Alpha")
        try "Live.\n".write(to: p.contextFile, atomically: true, encoding: .utf8)
        let doc = p.docs.appendingPathComponent("Spec.md")
        try "PUBLIC_SPEC\n".write(to: doc, atomically: true, encoding: .utf8)
        let delivery = ContextDelivery(log: DeliveryLog(fileURL: ws.vault.state.appendingPathComponent("deliveries.jsonl")))

        let first = await ContextAssembler().assemble(p)
        #expect(try delivery.writeFile(first, for: p))
        #expect(try String(contentsOf: p.output, encoding: .utf8).contains("PUBLIC_SPEC"))

        try "PUBLIC_SPEC\nSECRET_NOW #private\n".write(to: doc, atomically: true, encoding: .utf8)
        let second = await ContextAssembler().assemble(p)
        #expect(second.warnings == ["1 private note left out."])
        #expect(try delivery.writeFile(second, for: p), "the kept-current file is rewritten")
        let kept = try String(contentsOf: p.output, encoding: .utf8)
        #expect(!kept.contains("SECRET_NOW"))
        #expect(!kept.contains("PUBLIC_SPEC"))
        #expect(try !delivery.writeFile(second, for: p), "unchanged again: no rewrite")
    }

    @Test func stubsReportNotConnectedAndEverythingIsLoggedWithoutText() async throws {
        let ws = makeWorkspace()
        let log = DeliveryLog(fileURL: ws.vault.state.appendingPathComponent("deliveries.jsonl"))
        let delivery = ContextDelivery(log: log)
        let results = await delivery.deliverBound(
            context("# Alpha\n\nsecret plan\n"),
            manifest: ProjectManifest(harnesses: [.claudeCode, .opencode], routerSync: true)
        )
        #expect(results.map(\.0) == [.harness(.claudeCode), .harness(.opencode), .router])
        #expect(results.allSatisfy { if case .notConnected? = $0.1 { true } else { false } })
        delivery.recordClipboard(context())
        let records = log.records()
        #expect(records.count == 4)
        #expect(records.filter(\.ok).map(\.target) == [.clipboard])
        let raw = try String(contentsOf: log.fileURL, encoding: .utf8)
        #expect(!raw.contains("secret plan"), "the log never holds context text")
    }

    @Test func aRealConnectorIsUsedWhenProvided() async {
        struct Recorder: HarnessConnector {
            let kind = HarnessKind.claudeCode
            func deliver(_ context: AssembledContext) async throws {}
        }
        let log = DeliveryLog(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("ctx-log-\(UUID().uuidString).jsonl"))
        var delivery = ContextDelivery(log: log)
        delivery.harnesses[.claudeCode] = Recorder()
        let results = await delivery.deliverBound(context(), manifest: ProjectManifest(harnesses: [.claudeCode]))
        #expect(results.count == 1 && results[0].1 == nil)
        #expect(log.records().first?.ok == true)
    }
}

@Suite struct WriteDocumentTests {
    @Test func writesOnlyExistingDocs() throws {
        let ws = makeWorkspace()
        try ws.apply(.createProject(name: "Alpha"))
        let p = ws.project("Alpha")
        try "old".write(to: p.docs.appendingPathComponent("Spec.md"), atomically: true, encoding: .utf8)
        try ws.apply(.writeDocument(project: "Alpha", fileName: "Spec.md", text: "new"))
        #expect(try String(contentsOf: p.docs.appendingPathComponent("Spec.md"), encoding: .utf8) == "new")
        #expect(throws: WorkspaceError.noSuchDocument) { try ws.apply(.writeDocument(project: "Alpha", fileName: "New.md", text: "x")) }
        #expect(throws: WorkspaceError.noSuchDocument) { try ws.apply(.writeDocument(project: "Alpha", fileName: "../context.md", text: "x")) }
    }
}

@Suite struct ImportResolutionTests {
    @Test func importResolvesAndTracksContextEdits() async throws {
        let ws = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws.vault.root) }
        try ws.apply(.createProject(name: "Import Project"))
        let project = ws.project("Import Project")
        let delivery = ContextDelivery(log: DeliveryLog(fileURL: ws.vault.state.appendingPathComponent("deliveries.jsonl")))
        let importer = ws.vault.root.appendingPathComponent("consumer/CLAUDE.md")
        try FileManager.default.createDirectory(at: importer.deletingLastPathComponent(), withIntermediateDirectories: true)
        let line = ContextDelivery.importLine(for: project)
        #expect(line.hasPrefix("@/"))
        try (line + "\n").write(to: importer, atomically: true, encoding: .utf8)
        let saved = try String(contentsOf: importer, encoding: .utf8).trimmingCharacters(in: .newlines)
        let resolved = URL(fileURLWithPath: String(saved.dropFirst()), relativeTo: importer.deletingLastPathComponent()).standardizedFileURL
        #expect(resolved == project.output.standardizedFileURL)
        for text in ["Initial context", "Edited context"] {
            let store = ws.store(for: .project("Import Project"))
            let note = try #require(store.liveNotes.first)
            try ws.apply(.setText(.project("Import Project"), id: note.id, text: text))
            let assembled = await ContextAssembler().assemble(project)
            try delivery.writeFile(assembled, for: project)
            #expect(FileManager.default.fileExists(atPath: resolved.path))
            #expect(try String(contentsOf: resolved, encoding: .utf8) == assembled.text)
            #expect(assembled.text.contains(text))
        }
    }
}

/// Every copy of a project's context goes through `AssembledContext`.
@Suite struct BlackedOutContextTests {
    final class Kept: HarnessConnector, RouterSync, @unchecked Sendable {
        let kind = HarnessKind.claudeCode
        private let lock = NSLock()
        private var kept: [String] = []
        var texts: [String] { lock.withLock { kept } }
        func deliver(_ context: AssembledContext) async throws { lock.withLock { kept.append(String(describing: context)) } }
        func push(_ context: AssembledContext) async throws { lock.withLock { kept.append(String(describing: context)) } }
    }

    @Test func passwordsStayBehindOnEveryWayOut() async throws {
        let token = "gh" + "p_" + "a8Kd03Lx92Mq5Vt71Zb64Nc08Rj35Hw29PfQ", password = "Zebra-41x-Lamp"
        let ws = makeWorkspace()
        defer { try? FileManager.default.removeItem(at: ws.vault.root) }
        try ws.apply(.createProject(name: "Alpha"))
        try ws.apply(.setHarness(project: "Alpha", .claudeCode, enabled: true))
        try ws.apply(.setRouterSync(project: "Alpha", enabled: true))
        let p = ws.project("Alpha")
        let live = "Password: \(password)\n"
        try live.write(to: p.contextFile, atomically: true, encoding: .utf8)
        try "again \(password)\npassword: \(password)\n".write(to: p.docs.appendingPathComponent("\(token).md"), atomically: true, encoding: .utf8)
        try Data([1]).write(to: p.docs.appendingPathComponent("\(token).png"))
        try "private: \(token) #private\n".write(to: p.docs.appendingPathComponent("Mine.md"), atomically: true, encoding: .utf8)

        let context = await ContextAssembler().assemble(p)
        #expect(context.blackedOut == 2 && context.text.hasSuffix("\n2 passwords or keys were blacked out.\n"))
        #expect(context.privateNotesLeftOut == 1)
        #expect(context.text.hasPrefix("# Alpha\n\nPassword: [blacked out]\n"))
        let kept = Kept()
        let delivery = ContextDelivery(log: DeliveryLog(fileURL: ws.vault.state.appendingPathComponent("log")), harnesses: [.claudeCode: kept], router: kept)
        try delivery.writeFile(context, for: p)
        _ = await delivery.deliverBound(context, manifest: p.manifest())
        let texts = kept.texts + [context.text, try String(contentsOf: p.output, encoding: .utf8)]
        #expect(texts.count == 4)
        #expect(context.sources == ["Live context", "[blacked out]", "[blacked out]"])
        // A password alone in a sentence, with no label, can't be known.
        for text in texts { #expect(!text.contains("a8Kd") && !text.contains("Password: Zebra") && !text.contains("password: Zebra")) }
        #expect(try String(contentsOf: p.contextFile, encoding: .utf8) == live, "the person's own file is untouched")
        // The same text again writes nothing, although the mark stands in it.
        #expect(try !delivery.writeFile(await ContextAssembler().assemble(p), for: p))
    }

    @Test func namesAndWarningsAreCoveredToo() throws {
        let token = "gh" + "p_" + "a8Kd03Lx92Mq5Vt71Zb64Nc08Rj35Hw29PfQ"
        let context = AssembledContext(project: "Mill \(token)", text: "# a\n", sources: ["b \(token)", "Plain"], warnings: ["“\(token)” couldn't be read."], truncated: false)
        #expect(!String(describing: context).contains("a8Kd"))
        #expect(context.sources == ["b [blacked out]", "Plain"] && context.project == "Mill [blacked out]")
        // The log of deliveries is a file that an AI may read.
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: log) }
        ContextDelivery(log: DeliveryLog(fileURL: log)).recordClipboard(context)
        #expect(try !String(contentsOf: log, encoding: .utf8).contains("a8Kd"))
    }

    @Test func nothingToHideAddsNothing() {
        let context = AssembledContext(project: "a", text: "# a\n", sources: [], warnings: [], truncated: false)
        #expect(context.text == "# a\n" && context.blackedOut == 0)
    }
}

/// "No AI ever sees" on the way to a harness: tags, folders, projects.
@Suite struct HiddenFromAIsPackTests {
    private struct Bench {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ctx-pack-\(UUID().uuidString)")
        var settings: URL { folder.appendingPathComponent("settings.json") }
        let ws: Workspace

        init() throws {
            let settings = folder.appendingPathComponent("settings.json")
            ws = Workspace(vault: BaseVault(root: folder.appendingPathComponent("vault"), hiddenList: .settings(settings)))
            try ws.apply(.createProject(name: "Mill"))
            try put("Live words.\n", "Projects/Mill/context.md")
            try put("open words\n", "Projects/Mill/docs/Open.md")
            try put("held words #client\n", "Projects/Mill/docs/Tagged.md")
            try put("held words\n", "Projects/Mill/docs/Inner/x.md")
            try put("a,held\n1,#client\n", "Projects/Mill/docs/held.csv")
        }

        var mill: ProjectFiles { ws.project("Mill") }
        func put(_ text: String, _ path: String) throws {
            let url = ws.vault.root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func hide(_ list: String...) throws {
            try JSONSerialization.data(withJSONObject: ["ais": ["noAIEverSees": list]]).write(to: settings, options: .atomic)
        }
        func done() { try? FileManager.default.removeItem(at: folder) }
    }

    @Test func aPackFollowsTheList() async throws {
        let b = try Bench(), log = DeliveryLog(fileURL: b.folder.appendingPathComponent("log.jsonl"))
        defer { b.done() }
        let delivery = ContextDelivery(log: log)
        func pack() async throws -> AssembledContext {
            let pack = await ContextAssembler().assemble(b.mill)
            _ = try delivery.writeFile(pack, for: b.mill)
            return pack
        }
        #expect(try await pack().text.contains("held words"))
        try b.hide("#client")
        let tagged = try await pack()
        #expect(tagged.text.contains("open words") && !tagged.text.contains("held") && tagged.privateNotesLeftOut == 2)
        #expect(try String(contentsOf: b.mill.output, encoding: .utf8) == tagged.text)

        // The documents only, then the whole project.
        try b.hide("Projects/Mill/docs/")
        let live = try await pack()
        #expect(live.withheld == nil && live.text.contains("Live words.") && !live.text.contains("open words"))
        for line in ["Projects/Mill/", "Projects/"] {
            try b.hide(line)
            let none = try await pack()
            #expect(none.withheld == .hidden && !none.text.contains("words.") && none.sources.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: b.mill.output.path), "the kept-current file goes")
            let manifest = ProjectManifest(harnesses: [.claudeCode], routerSync: true)
            let results = await delivery.deliverBound(none, manifest: manifest)
            #expect(results.count == 2 && results.allSatisfy { $0.1 != nil })
        }
        // And comes back.
        try b.hide()
        #expect(try await pack().text.contains("held words"))
        #expect(FileManager.default.fileExists(atPath: b.mill.output.path))

        for damaged in ["{", #"{"ais":{"noAIEverSees":["Gone/"]}}"#] {
            try Data(damaged.utf8).write(to: b.settings)
            let unknown = try await pack()
            #expect(unknown.withheld == .unknown && unknown.text == HiddenListError.message)
            #expect(try String(contentsOf: b.mill.output, encoding: .utf8) == HiddenListError.message)
        }
    }

    /// The kept-current file is there for any AI, so a pack marked Client data
    /// goes in only when the context is made for one AI that it lists.
    @Test func aClientDataPackIsOnlyForTheAIsItLists() async throws {
        let b = try Bench()
        defer { b.done() }
        let pack = "---\ntype: pack\nclient_data: true\nallowed_ais: [helper]\n---\nclient words\n"
        try b.put(pack, "Projects/Mill/docs/Pack.md")
        try b.put(pack, "Linked/Pack.md")
        let linked = ObsidianConnector(id: "obs", displayName: "Notes", root: b.folder.appendingPathComponent("vault/Linked"))
        try b.ws.apply(.attachReference(project: "Mill", ProjectReference(ref: VaultNoteRef(vaultID: "obs", noteID: "Pack.md"), title: "Pack")))
        for (ai, opens) in [(nil, false), ("other", false), ("Helper", true)] as [(String?, Bool)] {
            let made = await ContextAssembler().assemble(b.mill, for: ai, connectors: ["obs": linked])
            #expect(made.text.contains("open words") && made.text.contains("client words") == opens)
            #expect(made.text.contains("Pack") == opens && made.privateNotesLeftOut == (opens ? 0 : 2))
        }
        // The project's own page may be such a pack too.
        try b.put(pack, "Projects/Mill/context.md")
        #expect(await !ContextAssembler().assemble(b.mill).text.contains("client words"))
    }

    /// A linked note by its tag, and by its place when its vault lies in a
    /// hidden folder.
    @Test func linkedNotesAreAskedToo() async throws {
        let b = try Bench()
        defer { b.done() }
        try b.put("The API uses held tokens. #client\n", "Linked/Notes/Auth.md")
        let linked = ObsidianConnector(id: "obs", displayName: "Notes", root: b.ws.vault.root.appendingPathComponent("Linked/Notes"))
        try b.ws.apply(.attachReference(project: "Mill", ProjectReference(ref: VaultNoteRef(vaultID: "obs", noteID: "Auth.md"), title: "Auth")))
        func text() async -> String { await ContextAssembler().assemble(b.mill, connectors: ["obs": linked]).text }
        try b.hide()
        #expect(await text().contains("held tokens"))
        for line in ["#client", "Linked/", "Linked/Notes/"] {
            try b.hide(line)
            let text = await text()
            #expect(text.contains("open words") && !text.contains("held tokens") && !text.contains("Auth"), "\(line)")
        }
    }
}
