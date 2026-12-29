import AppKit
import ContextDomain
import ContextIndex
import SwiftUI

/// A photo held over a table of notes shows the rows it would add (board 27).
///
/// The tables are `NoteTableExtension`'s; this lays a target for drags over
/// each of them and draws the ghost. Until the photo is let go nothing is
/// written, and moving away or Esc takes all of it from the page. Where a rule
/// can't work, because there is no key, no reader or the note is private, the
/// drop is what it was without this (`DropTarget`).
@MainActor
final class DropExtension: EditorExtension, DropTaker {
    /// Tests put their own here.
    var environment: DropEnvironment
    private weak var textView: ContextTextView?
    private var layer: PageLayer?
    private var privacy: WriterPrivacy?
    private(set) var targets: [(target: DropTarget, host: PageHost, model: NoteTableModel)] = []
    let ghost = PageHost()
    private(set) var list: NSView?
    private(set) var popover: NSPopover?
    private var watch: [NSObjectProtocol] = []

    /// What a drag brings, looked at once for each drag.
    private var drag: (number: Int, thing: DropThing?, failed: DropTarget?)?
    private(set) var work: PhotoRows?
    private weak var workTarget: DropTarget?
    /// The rows of the last photo, so that one that comes back costs nothing.
    private var last: (key: Key, work: PhotoRows)?
    private var note: LibraryItemID?
    private var showing: Task<Void, Never>?
    /// Where the caret was when the photo was let go.
    private var caret: NSRange?

    private struct Key: Equatable {
        /// Nil for a picture that is no file: that one goes by its drag.
        var photo: URL?
        var drag: Int?
        var changed: Date?
        var size: Int?
        var table: ObjectIdentifier
        var source: PageParts.Source
        var folder: String
        var rows: Int
    }

    init(_ environment: DropEnvironment = .live) { self.environment = environment }

    isolated deinit { watch.forEach(NotificationCenter.default.removeObserver) }

    // MARK: - The page

    func install(textView: ContextTextView, scroll: NSScrollView) {
        self.textView = textView
        let layer = PageLayer(over: textView)
        self.layer = layer
        ghost.isHidden = true
        layer.addSubview(ghost)
        privacy = environment.privacy(textView)
    }

    func textChanged(edit: TextEdit) {
        privacy?.textChanged()
        work?.addsWithReturn = false
    }

    /// Whoever writes on means a new line with Return, and not the rows.
    func selectionChanged(_ range: NSRange) { if work?.isLetGo == true, range != caret { work?.addsWithReturn = false } }

    func styling(storage: NSTextStorage, lines: NSRange?) {
        guard lines == nil else { return }
        privacy?.textChanged()
        let next = textView?.heldPage?.openEditor.note
        guard next != note else { return }
        // Rows that wait for a yes were for the note that was here.
        stop()
        (note, last) = (next, nil)
    }

    func laidOut() {
        sync()
        place()
    }

    func escape() -> Bool {
        guard work?.isLetGo == true else { return false }
        stop()
        return true
    }

    /// Its button says ↩.
    var comesBeforeVim: Bool { work?.isLetGo == true }
    var isOffering: Bool { work?.isLetGo == true }

    func keyDown(_ event: NSEvent) -> Bool {
        guard let work, work.isLetGo, work.stage == .ready, work.addsWithReturn, [36, 76].contains(event.keyCode),
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else { return false }
        add()
        return true
    }

    /// One target over each table that is on the page now.
    private func sync() {
        guard let layer, let tables = textView?.extensions.lazy.compactMap({ $0 as? NoteTableExtension }).first?.tables else { return }
        guard tables.count != targets.count || zip(tables, targets).contains(where: { $0.host !== $1.host || $0.model !== $1.model }) else { return }
        targets.forEach { $0.target.removeFromSuperview() }
        watch.forEach(NotificationCenter.default.removeObserver)
        watch = []
        if let work, !tables.contains(where: { $0.model === work.model }) { stop() }
        targets = tables.map { host, model in
            let target = DropTarget([.fileURL, .png, .tiff], taker: self)
            layer.addSubview(target)
            // A table finds its place in several goes, and tells nobody else.
            host.postsFrameChangedNotifications = true
            watch.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: host, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
            model.showSource = { [weak self, weak host] row, source in
                guard let self, let host else { return false }
                show(source, of: row, in: model, host)
                return true
            }
            if work?.model === model { workTarget = target }
            return (target, host, model)
        }
    }

    /// The target is as large as its table; while the rows are shown it also
    /// takes in those and the width of the page, so that neither the page
    /// moving aside nor the way to the rows ends the drop.
    private func place() {
        guard let layer else { return }
        for (target, host, model) in targets {
            var frame = host.frame
            if let work, work.model === model, !ghost.isHidden {
                let at = ghostFrame(work, host)
                ghost.place(at)
                // The page got narrower for the list, or its text larger.
                if let look = look(work, host), ghost.key as? Look != look { draw(work, look) }
                frame = frame.union(at)
                (frame.origin.x, frame.size.width) = (0, layer.bounds.width)
            }
            if target.frame != frame { target.frame = frame }
        }
    }

    private func metrics(_ host: PageHost) -> NoteTableMetrics? { host.key as? NoteTableMetrics }

    struct Look: Equatable {
        var metrics: NoteTableMetrics
        var gap: CGFloat
    }

    private func bottom(_ work: PhotoRows, _ metrics: NoteTableMetrics, _ host: PageHost) -> CGFloat {
        host.frame.minY + metrics.height(work.model) - metrics.footTop - metrics.foot
    }

    /// The part of the page that is seen, without what an AI's row covers.
    private func seen(_ view: ContextTextView) -> NSRect {
        var seen = view.visibleRect
        guard let scroll = view.enclosingScrollView else { return seen }
        seen.size.height = max(0, min(seen.maxY, scroll.contentView.bounds.maxY - scroll.contentInsets.bottom) - seen.minY)
        return seen
    }

    private func look(_ work: PhotoRows, _ host: PageHost) -> Look? {
        guard let metrics = metrics(host), let view = textView else { return nil }
        return Look(metrics: metrics, gap: DropGhost.gap(work, metrics, room: seen(view).maxY - bottom(work, metrics, host)))
    }

    private func ghostFrame(_ work: PhotoRows, _ host: PageHost) -> NSRect {
        guard let look = look(work, host), case let metrics = look.metrics, let view = textView else { return .zero }
        let height = DropGhost.height(work, metrics, gap: look.gap)
        var y = bottom(work, metrics, host)
        // The end of a long table may be far below what is seen.
        let seen = seen(view)
        // It then lies over the last rows that are, never over half of one.
        if seen.height > height, y + height > seen.maxY {
            y = max(seen.minY, y - ((y + height - seen.maxY) / metrics.row).rounded(.up) * metrics.row)
        }
        return NSRect(x: host.frame.minX, y: y, width: host.frame.width, height: height)
    }

    // MARK: - A drag

    func takes(_ drag: any NSDraggingInfo, at target: DropTarget) -> Bool {
        guard !environment.isOptionDown(), let (_, host, model) = targets.first(where: { $0.target === target }) else { return false }
        if self.drag?.number != drag.draggingSequenceNumber {
            forgetDrag()
            self.drag = (drag.draggingSequenceNumber, DropThing.photo(on: drag.draggingPasteboard), nil)
        }
        guard let thing = self.drag?.thing, DropRule.rule(from: .photo, onto: .table)?.makes == .rows else { return false }
        if let work, work.isLetGo {
            // The rows of another photo are on their way. This one must not
            // go in the text instead: `letGo` says that it has to wait.
            guard hasFailed(work) else { return true }
            stop()
        }
        if let work, workTarget === target {
            // Not again in this drag: it is an ordinary drop from here on.
            if hasFailed(work) { self.drag?.failed = target }
            return !hasFailed(work)
        }
        guard self.drag?.failed !== target else { return false }
        guard !host.isHidden, host.alphaValue == 1, model.isReady, environment.canRead(), environment.hasKey(), privacy?.mayRead() == true else { return false }
        begin(thing, drag, on: model, target)
        return true
    }

    private func hasFailed(_ work: PhotoRows) -> Bool { if case .failed = work.stage { true } else { false } }

    private func begin(_ thing: DropThing, _ drag: any NSDraggingInfo, on model: NoteTableModel, _ target: DropTarget) {
        stop()
        let photo: URL? = if case .photo(let file) = thing { file } else { nil }, board = drag.draggingPasteboard
        let facts = photo.flatMap { try? URL(fileURLWithPath: $0.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) }
        let key = Key(
            photo: photo, drag: photo == nil ? drag.draggingSequenceNumber : nil, changed: facts?.contentModificationDate, size: facts?.fileSize,
            table: ObjectIdentifier(model), source: model.source, folder: model.plan.folder, rows: model.total ?? 0)
        if let last, last.key == key {
            work = last.work
        } else {
            guard let vault = textView?.heldPage?.openEditor.notes.workspace().vault else { return }
            let new = PhotoRows(photo, on: model) { DropThing.picture(on: board) }
            // No question about a large job in the middle of a drag: it is a no.
            new.start(environment, textGuard: ContextWindowController.textGuard(vault), window: LargeJobWindowBox(nil)) { [weak self] in
                guard let self, work != nil else { return false }
                return environment.hasKey() && privacy?.mayReadNow() == true
            }
            work = new
            last = (key, new)
        }
        workTarget = target
        work?.onChange = { [weak self] in self?.changed() }
        changed()
    }

    private func changed() {
        guard let work, let host = targets.first(where: { $0.model === work.model })?.host, let look = look(work, host) else { return }
        let isShown = work.stage != .waiting && (work.isLetGo || !hasFailed(work))
        if isShown {
            draw(work, look)
            if !work.isLetGo { showList() } else { hideList() }
        } else { hideList() }
        ghost.isHidden = !isShown
        if isShown, work.stage != .reading, let view = textView {
            NSAccessibility.post(element: view, notification: .announcementRequested, userInfo: [.announcement: work.sentence])
        }
        place()
    }

    private func draw(_ work: PhotoRows, _ look: Look) {
        ghost.key = look
        ghost.show(DropGhost(work: work, metrics: look.metrics, gap: look.gap, add: { [weak self] in self?.add() }, place: { [weak self] in self?.placePath() }, close: { [weak self] in self?.stop() }))
    }

    func left(_ target: DropTarget) {
        guard workTarget === target, work?.isLetGo != true else { return }
        stop()
    }

    func ended(_ target: DropTarget) { if work?.isLetGo != true { forgetDrag() } }

    func letGo(_ target: DropTarget) {
        guard let work else { return }
        guard !work.isLetGo else {
            if workTarget === target { work.hasRefusedOther = true } else { targets.first { $0.target === target }?.model.notice = PhotoRows.oneAtATime }
            return
        }
        guard workTarget === target else { return }
        guard work.stage != .ready else { return add() }
        work.take()
        caret = textView?.selectedRange()
        work.addsWithReturn = true
        work.isLetGo = true
    }

    /// There are no rows, so the file goes in the note by its path, as any
    /// other that is dropped there. Below the table, which stays one.
    func placePath() {
        guard let work, let photo = work.photo, let view = textView, view.isEditable, !view.hasMarkedText(),
              let part = view.extensions.lazy.compactMap({ $0 as? NoteTableExtension }).first,
              let index = part.tables.firstIndex(where: { $0.model === work.model }), part.parts.tables.indices.contains(index) else { return }
        let text = view.string as NSString, end = min(NSMaxRange(part.parts.tables[index].lines), text.length)
        let hasBreak = end > 0 && text.character(at: end - 1) == 0x0A
        stop()
        view.window?.makeFirstResponder(view)
        view.writeForThem { view.insertText(hasBreak ? photo.path + "\n" : "\n" + photo.path, replacementRange: NSRange(location: end, length: 0)) }
        view.nameLastStep("Add File Path")
    }

    private func add() {
        guard let work else { return }
        // It stays when it couldn't be done, and the table says why.
        let isDone = work.add()
        if isDone { last = nil }
        stop()
        guard isDone, let view = textView else { return }
        view.window?.makeFirstResponder(view)
        NSAccessibility.post(element: view, notification: .announcementRequested, userInfo: [.announcement: "\(work.count) added. Undo takes them back."])
    }

    /// Takes everything of a drop off the page. Nothing was written.
    func stop() {
        if let work {
            // One that isn't done yet has cost nothing worth keeping.
            work.cancel()
            if work.stage != .ready { last = nil }
            if work.isLetGo { forgetDrag() }
            (work.isLetGo, work.hasRefusedOther) = (false, false)
        }
        (work, workTarget) = (nil, nil)
        ghost.isHidden = true
        hideList()
        place()
    }

    private func forgetDrag() { drag = nil }

    // MARK: - The list beside the page

    /// The page only moves aside for it. Its text must not be laid out anew:
    /// the table would go somewhere else, away from the pointer. So the list is
    /// there only where the column of text keeps its whole width.
    private func showList() {
        guard list == nil, let view = textView, let scroll = view.enclosingScrollView, let content = view.window?.contentView, view.sideRoom == 0 else { return }
        // What `placePage` leaves beside a column that is as wide as before.
        let room = min(DropList.width, 2 * view.textContainerInset.width - 120)
        guard room >= DropList.width - DropList.slack else { return }
        let container: NSView = content is ZenContainerView ? content : scroll
        let hosting = NSHostingView(rootView: DropList())
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hosting, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            hosting.widthAnchor.constraint(equalToConstant: DropList.width), hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor, constant: container === content ? 64 : 24),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -64),
        ])
        list = hosting
        // The AIs' reasons are in the same margin.
        MarginNotes.of(view)?.isCovered = true
        view.sideRoom = room
    }

    private func hideList() {
        guard let list else { return }
        list.removeFromSuperview()
        self.list = nil
        textView?.sideRoom = 0
        textView.flatMap(MarginNotes.of)?.isCovered = false
    }

    // MARK: - Where a row was read

    private func show(_ source: PhotoSource, of row: NoteRow, in model: NoteTableModel, _ host: PageHost) {
        showing?.cancel()
        popover?.close()
        showing = Task { [weak self, environment, weak host] in
            let name = (source.photo as NSString).lastPathComponent
            // Without its photo a row is a note like any other.
            @MainActor func openNote(_ why: String) {
                guard !Task.isCancelled, host?.window != nil else { return }
                model.notice = why
                model.open?(row.path)
            }
            guard let url = await model.find(source, of: row) else { return openNote("“\(name)” isn’t in your notes anymore.") }
            guard let cut = try? await environment.cut(url, source.spot) else { return openNote("“\(name)” couldn’t be opened.") }
            guard let self, let host, !Task.isCancelled, host.window != nil else { return }
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = NSHostingController(rootView: PhotoSpotView(
                cut: cut, name: name, row: row.name,
                openNote: { [weak popover] in
                    popover?.close()
                    model.open?(row.path)
                },
                openPhoto: { [weak popover] in
                    popover?.close()
                    if let path = model.inVault(url) { model.open?(path) }
                }))
            let cell = metrics(host).flatMap { metrics in
                model.look == .table ? model.columns.first(where: \.isName).flatMap { metrics.frame(of: .init(path: row.path, column: $0.key), in: model) } : nil
            }
            popover.show(relativeTo: cell ?? host.bounds, of: host, preferredEdge: .maxY)
            self.popover = popover
        }
    }
}
