import AppKit
import ContextDomain
import ContextStore
import ContextVault
import SwiftUI

/// A single, non-key panel. No responder changes when an app asks a question.
@MainActor
final class PageRequests {
    private(set) var panel: NSPanel?
    private(set) var generation = UUID()
    private var expiry: Task<Void, Never>?
    private var cancel: (() -> Void)?
    private var accept: (() -> Void)?
    func openOfferedPage() { accept?() }

    /// For both named links and confirmed deliveries. Call again on Open:
    /// the same path may have changed owners or become private meanwhile.
    func target(_ path: String, from agent: String, on page: ContextWindowController) -> NoteLocation? {
        let vault = page.workspace.vault
        guard let file = ShownFileGate(vault: vault, agent: agent).note(path),
              !hasPendingEdits(at: file, on: page) else { return nil }
        return page.workspace.locate(relativePath: path)
    }

    /// Pack questions and cell editors have their own responder. A pause in
    /// hardware keys says nothing about dictation or an input method there.
    private func fieldIsEditing(_ window: NSWindow?) -> Bool {
        guard let window, window.isVisible, let responder = window.firstResponder,
              !(responder is ContextTextView) else { return false }
        if let text = responder as? NSTextView { return text.isEditable || text.hasMarkedText() }
        return responder is NSTextInputClient || (responder as? NSTextField)?.isEditable == true
    }

    /// Popovers can have a separate key window. Follow child windows too:
    /// the application may lose key status while the person is composing.
    private func editingFields(_ page: ContextWindowController) -> [NSWindow] {
        var windows = [page.window, page.library.window, NSApp.keyWindow].compactMap { $0 }
        var seen = Set<ObjectIdentifier>(), fields: [NSWindow] = []
        while let window = windows.popLast() {
            guard seen.insert(ObjectIdentifier(window)).inserted else { continue }
            if fieldIsEditing(window) { fields.append(window) }
            windows += window.childWindows ?? []
        }
        return fields
    }

    func hasPendingEdits(at file: URL, on page: ContextWindowController) -> Bool {
        // The Library can still be saving Keep From AIs or Leave Out for a
        // previous selection. Disk permissions can lag behind those clicks.
        if page.library.model?.ai.mustSettle == true { return true }
        // A specialized field can hold provisional text outside OpenEditor.
        // Count it against the actual open page as well as a pending selection.
        let fields = editingFields(page)
        var pending = Set<LibraryItemID>()
        if !fields.isEmpty, let model = page.library.model {
            if let item = model.selection { pending.insert(item) }
            if let item = model.editor.note { pending.insert(item) }
        }
        return page.openNotes.hasPendingEdits(at: file, including: pending)
    }

    /// A click on Open cannot discard a failed cell submission or queue
    /// a Library selection behind a board save. Leave these to the person.
    func canNavigate(_ page: ContextWindowController) -> Bool {
        page.circleAsk == nil && page.library.model?.delaysDelivery != true && NoteTableSource.of(page.openNotes)?.hasDraft != true &&
            editingFields(page).isEmpty
    }

    func busy(_ page: ContextWindowController) -> Bool {
        !canNavigate(page) || page.prompt.phase == .solid || page.library.prompt.phase == .solid ||
            page.window.attachedSheet != nil || page.library.window?.attachedSheet != nil || NSApp.modalWindow != nil ||
            page.openNotes.editors.contains { editor in
                editor.view?.hasMarkedText() == true || editor.view?.isMouseBusy == true ||
                    editor.lastInput.map { $0.duration(to: .now) < .milliseconds(1200) } == true
            } ||
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) < 1.2
    }

    enum Delivery { case refused, offered, opened(ContextWindowController.Destination) }

    func deliver(_ path: String, from agent: String, on page: ContextWindowController, needsClick: Bool = false) -> Delivery {
        // A slow disk check must never outlast the protection for recent input.
        let wasBusy = needsClick || busy(page)
        guard panel == nil, let destination = target(path, from: agent, on: page) else { return .refused }
        let name = agent == "servitor" ? "Servitor" : agent
        if wasBusy || busy(page) {
            let offered = offer(page, from: name) { [weak page] in
                guard let page, page.pageRequests.canNavigate(page), page.pageRequests.target(path, from: agent, on: page) == destination else { return }
                if page.prompt.phase == .solid { page.prompt.close() }
                _ = page.openDestination(path: path, openedBy: name, expecting: destination)
            }
            return offered ? .offered : .refused
        }
        guard let opened = page.openDestination(path: path, openedBy: name, expecting: destination) else { return .refused }
        return .opened(opened)
    }

    @discardableResult
    func offer(_ page: ContextWindowController, from name: String, open: @escaping () -> Void) -> Bool {
        guard panel == nil else { return false }
        let initial = page.workspace
        present(on: page, title: "Ready from \(name)", choices: ["Open"], seconds: 90) { [weak page] index in
            guard index == 0, page?.workspace === initial else { return }
            open()
        }
        return true
    }

    func receive(_ envelope: DisplayEnvelope, on page: ContextWindowController) -> Bool {
        let name = envelope.agent == "servitor" ? "Servitor" : envelope.agent
        // There is no waiting caller or proof the person asked. A pause in
        // typing is not consent to cover the editor or switch applications.
        if envelope.kind == ShowRequest.kind {
            guard panel == nil, ShowRequest(payload: envelope.payload) != nil else { return false }
            return offer(page, from: name) { [weak page] in
                guard let page, page.pageRequests.canNavigate(page) else { return }
                if page.prompt.phase == .solid { page.prompt.close() }
                page.presentWalkthrough(envelope)
            }
        }
        let receivingInput = envelope.kind == "show_note" && busy(page)
        let exchange = DisplayExchange(page.workspace.vault)
        guard exchange.isWaiting(envelope.id) else { return true }
        func answer(_ data: Data = Data()) {
            guard Date().timeIntervalSince(envelope.created) < 90, exchange.isWaiting(envelope.id) else { return }
            try? exchange.send(DisplayEnvelope(id: envelope.id, agent: envelope.agent, kind: envelope.kind, payload: data), reply: true)
            Task.detached {
                try? await Task.sleep(for: .seconds(15))
                exchange.discard(envelope.id)
            }
        }
        if envelope.kind == "pointing" {
            guard panel == nil, envelope.agent == "servitor", let tour = page.walkthrough,
                  tour.model.agent == envelope.agent, tour.canPreview,
                  let id = UUID(uuidString: String(decoding: envelope.payload, as: UTF8.self)),
                  tour.receipt == id, Date().timeIntervalSince(envelope.created) < 5 else { answer(); return true }
            let step = tour.model.pageID
            let alive = { [weak tour] in tour?.model.pageID == step && tour?.canPreview == true && exchange.isWaiting(envelope.id) }
            present(on: page, title: "Let Servitor listen once? Context matches this step’s pointer rests to speech times. Nothing will move.",
                    choices: ["Preview once"], seconds: 18, alive: alive) { [weak tour] choice in
                guard choice == 0, alive(), Date().timeIntervalSince(envelope.created) < 24,
                      let channel = tour?.consent(to: id, exchange: exchange) else { answer(); return }
                answer(Data(channel.uuidString.utf8))
            }
            return true
        }
        if envelope.kind == "show_note" {
            guard Date().timeIntervalSince(envelope.created) < 16, let path = String(data: envelope.payload, encoding: .utf8) else {
                answer(); return true
            }
            switch deliver(path, from: envelope.agent, on: page, needsClick: receivingInput) {
            case .refused: answer()
            case .offered: answer(Data("waiting".utf8))
            case .opened(let destination):
                Task { @MainActor [weak page] in
                    for _ in 0..<40 {
                        guard let page, exchange.isWaiting(envelope.id) else { break }
                        if Self.presented(destination, on: page) {
                            answer(Data("presented".utf8)); return
                        }
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    answer(Data("unconfirmed".utf8))
                }
            }
            return true
        }
        guard panel == nil, page.walkthrough == nil, page.window.isVisible, let note = page.editor.note,
              let url = page.openNotes.url(of: note), let path = page.workspace.vault.relativePath(of: url),
              Date().timeIntervalSince(envelope.created) < 90 else { answer(); return true }
        let workspace = page.workspace
        let choices: [String]
        let title: String
        switch envelope.kind {
        case "ask":
            guard let question = try? JSONDecoder().decode(PageQuestion.self, from: envelope.payload),
                  question.path == path,
                  PageQuestion(question: question.question, choices: question.choices, path: path) != nil,
                  Self.readable(page, path, agent: envelope.agent) != nil else { answer(); return true }
            title = "\(name) asks: \(question.question)"
            choices = question.choices
        case "look":
            guard Self.readable(page, path, agent: envelope.agent) != nil else { answer(); return true }
            title = "Share this note’s path, selection and a picture of the visible text? The app identifies itself as \(name)."
            choices = ["Share once"]
        default: return false
        }
        let remaining = max(1, 89 - Int(Date().timeIntervalSince(envelope.created)))
        present(on: page, title: title, choices: choices, seconds: remaining, alive: { exchange.isWaiting(envelope.id) }) { [weak page] index in
            guard let index, let page, page.workspace === workspace, page.editor.note == note, page.window.isVisible,
                  let version = Self.readable(page, path, agent: envelope.agent) else { answer(); return }
            if envelope.kind == "look" {
                guard let reading = Self.picture(page, path, version) else { answer(); return }
                answer((try? JSONEncoder().encode(reading)) ?? Data())
            } else { answer((try? JSONEncoder().encode(index)) ?? Data()) }
        }
        return true
    }

    static func presented(_ destination: ContextWindowController.Destination, on page: ContextWindowController) -> Bool {
        guard NSApp.isActive else { return false }
        switch destination {
        case .library(let item):
            guard let window = page.library.window, window.isVisible, window.isKeyWindow else { return false }
            guard let model = page.library.model, model.selection == item, model.editor.note == item,
                  model.status == nil, page.openNotes.text(of: item) != nil else { return false }
            return true
        case .editor(let pad, let id):
            guard page.pad == pad, page.noteID == id, page.window.isVisible, page.window.isKeyWindow,
                  let view = page.editor.view, view.window === page.window else { return false }
            return page.window.firstResponder === view
        }
    }

    /// Only a saved public note with no omissions. A pending edit or IME
    /// composition can contain a new private tag or secret, so fail closed.
    static func readable(_ page: ContextWindowController, _ path: String, agent: String) -> String? {
        let vault = page.workspace.vault
        guard page.circleAsk == nil, page.library.model?.ai.pdf.hasQuestion != true,
              page.pad != .clipboard, let note = page.editor.note, let url = page.openNotes.url(of: note),
              vault.relativePath(of: url) == path, NotePath.isSafe(path),
              page.editor.view != nil, !page.pageRequests.hasPendingEdits(at: url, on: page),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 512 * 1024,
              ShownFileGate(vault: vault, agent: agent).note(path) != nil,
              let file = try? DocumentFile(reading: url), let data = try? file.data(limit: 512 * 1024),
              let text = String(data: data, encoding: .utf8), OpenNotes.shown(text) == page.openText,
              !Companion.isCompanion(text), BlackOut.cover(text).text == text,
              CompanionRule(vault: vault).verdict(for: url, hash: file.hash) == .whole else { return nil }
        guard PackManifest.mayOpen(text, ai: agent) else { return nil }
        return file.hash
    }

    /// Layout can count collapsed front matter as visible glyphs. Exclude it
    /// from both representations while retaining the editor's file offsets.
    static func shareableText(_ view: ContextTextView, visible: NSRange) -> (shown: String, selection: String)? {
        guard let storage = view.textStorage, !view.hasMarkedText(), !view.isMouseBusy,
              !view.extensions.contains(where: { ($0 as? StretchExtension)?.session != nil }) else { return nil }
        let string = storage.mutableString, chosen = view.selectedRange()
        guard view.collapsedHeader <= string.length, NSMaxRange(visible) <= string.length,
              NSMaxRange(chosen) <= string.length, chosen.length <= 10_000 else { return nil }
        let body = NSRange(location: view.collapsedHeader, length: string.length - view.collapsedHeader)
        let range = NSIntersectionRange(body, visible), selected = NSIntersectionRange(body, chosen)
        guard range.length > 0, range.length <= 30_000 else { return nil }
        // Use exactly the same exclusions for the picture and the selection.
        // Quiet links can hide an entire URL behind their visible label.
        func visibleText(_ part: NSRange) -> String {
            guard part.length > 0 else { return "" }
            var result = ""
            storage.enumerateAttributes(in: part) { attributes, run, _ in
                guard attributes[.collapsedSource] == nil else { return }
                if attributes[.quietMark] != nil && view.quiet.hides(run.location) { return }
                result += string.substring(with: run)
            }
            return result
        }
        let shown = visibleText(range)
        guard !shown.isEmpty else { return nil }
        // Without the marks around it, a value can stand right beside its label.
        // Nothing can be blacked out on a picture, so then nothing goes.
        let selection = visibleText(selected)
        guard BlackOut.cover([shown, selection]).allSatisfy(\.spots.isEmpty) else { return nil }
        return (shown, selection)
    }

    /// Render only the visible range as plain text, never a screen capture
    /// that could contain a different window, a prompt or an unsaved suggestion.
    static func picture(_ page: ContextWindowController, _ path: String, _ hash: String) -> PageReading? {
        guard let view = page.editor.view, view.textLayoutManager != nil, let range = view.shownRange,
              page.openText.hasSuffix(view.string), !view.string.isEmpty else { return nil }
        guard let (shown, selection) = shareableText(view, visible: range) else { return nil }
        let bounds = NSRect(x: 0, y: 0, width: 1024, height: 1200)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1200, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        ContextTheme.editorBackground.setFill()
        bounds.fill()
        (shown as NSString).draw(with: bounds.insetBy(dx: 24, dy: 24), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: ContextTheme.ink])
        NSGraphicsContext.restoreGraphicsState()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        return PageReading(path: path, selection: selection, picture: png, version: hash)
    }

    func invalidateOriginal() { generation = UUID() }
    func close() { invalidateOriginal(); cancel?() }

    private func present(on page: ContextWindowController, title: String, choices: [String], seconds: Int,
                         alive: @escaping () -> Bool = { true }, complete: @escaping (Int?) -> Void) {
        let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.level = .floating
        let finish: (Int?) -> Void = { [weak self, weak panel] result in
            guard let self, let panel, self.panel === panel else { return }
            self.expiry?.cancel()
            self.cancel = nil
            self.accept = nil
            self.panel = nil
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            complete(result)
        }
        let frame = page.window.frame
        let view = NSHostingView(rootView: PageChoice(title: title, choices: choices, finish: finish).frame(width: min(450, max(280, frame.width - 40))))
        panel.contentView = view
        let size = view.fittingSize
        panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.minY + 44, width: size.width, height: size.height), display: false)
        self.panel = panel
        cancel = { finish(nil) }
        if choices == ["Open"] { accept = { finish(0) } }
        if page.window.isVisible { page.window.addChildWindow(panel, ordered: .above) }
        panel.hidesOnDeactivate = false
        panel.orderFrontRegardless()
        expiry = Task {
            for _ in 0..<seconds {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if !alive() { break }
            }
            finish(nil)
        }
    }
}

private struct PageChoice: View {
    let title: String
    let choices: [String]
    let finish: (Int?) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text(verbatim: title).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { finish(nil) } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Dismiss").accessibilityIdentifier("page.dismiss")
            }
            ForEach(choices.indices, id: \.self) { i in
                Button { finish(i) } label: { Text(verbatim: choices[i]) }
                    .accessibilityIdentifier("page.choice.\(i)")
            }
        }
        .foregroundStyle(Color(nsColor: ContextTheme.ink))
        .padding(16).background(Color(nsColor: ContextTheme.panelBackground), in: RoundedRectangle(cornerRadius: 16))
    }
}
