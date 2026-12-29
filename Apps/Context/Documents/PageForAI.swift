import AppKit
import ContextAI
import ContextDocuments
import ContextDomain
import ContextStore
import ContextVault

/// What of a PDF may go to an AI right now: what the person left out, and
/// their note about it. The same rule as for `read_file`; its own gate is in a
/// module the app doesn't have.
struct PagePermit: Equatable, Sendable {
    let marks: LeaveOut
    let note: String?

    enum Refusal: Error, Equatable, Sendable {
        case hidden, unclear, changed, listUnreadable, elsewhere

        var sentence: String {
            switch self {
            case .hidden: "AIs get nothing from this file, so nothing was sent."
            case .unclear: "Context isn’t sure what you left out of this file, so nothing was sent. Open “What the AI reads” to settle it."
            case .changed: "This file, or what you leave out of it, changed just now. Ask again."
            case .listUnreadable: HiddenListError.messageForPerson
            case .elsewhere: "Ask works on files in your Context vault. This one is somewhere else, so nothing was sent."
            }
        }
    }

    /// Reads the disk each time. Call it off the main thread.
    init(for file: DocumentFile, path: String, in vault: BaseVault) throws(Refusal) {
        let parts = path.split(separator: "/")
        guard !parts.isEmpty, parts.first?.lowercased() != "clipboard", !parts.contains(where: { $0.hasPrefix(".") }) else { throw .hidden }
        let hidden: HiddenFromAIs
        do { hidden = try vault.hiddenFromAIs() } catch { throw .listUnreadable }
        guard !hidden.hides(at: file.url) else { throw .hidden }
        do { try file.checkUnchanged() } catch { throw .changed }
        let rule = CompanionRule(vault: vault)
        switch rule.verdict(for: file.url, hash: file.hash) {
        case .whole: marks = .nothing
        case .parts(let ids, let hash): marks = LeaveOut(ids: ids, sourceHash: hash)
        case .unclear: throw .unclear
        case .hidden: throw .hidden
        }
        note = rule.note(for: file.url, hash: file.hash)
    }
}

/// Makes a page of a PDF, or a circled part of one, ready for a model. The
/// pictures and the words come from `HandoverMaker`, so what the person left
/// out and passwords are painted over and missing in the same way as for every
/// other AI.
struct PageForAI: Sendable {
    let document: OpenedDocument
    /// In the vault.
    let path: String
    let vault: BaseVault
    var limits = HandoverLimits()

    private var file: DocumentFile { document.file }

    /// The pane has read the file already, and for a long scan that took
    /// minutes. It isn't read again unless it changed.
    private struct Known: DocumentReader {
        let document: OpenedDocument
        var formats: Set<DocumentFormat> { [document.file.format] }
        func passages(of file: DocumentFile) async throws -> [Passage] {
            guard file.hash == document.file.hash else { throw DocumentError.changedWhileReading }
            return document.passagesForPerson
        }
    }

    private var maker: HandoverMaker { HandoverMaker(registry: DocumentRegistry([Known(document: document)]), limits: limits) }

    /// One page, in the forms the person chose.
    func page(_ number: Int, as forms: Set<HandoverRequest.Form>) async throws -> AskPart {
        let permit = try permit()
        var part = part(permit, scope: .page(number))
        let pieces = try await pieces(HandoverRequest(part: .pages([number]), forms: forms), permit)
        var words: [String] = []
        for (index, piece) in pieces.enumerated() {
            switch piece {
            // The first says what file it is and what is missing from it.
            case .text(let text): if index == 0 { part.notes.append(text) } else { words.append(text) }
            case .picture(let picture): part.picture = RegionPicture(picture)
            case .data: break
            }
        }
        // Instead of the words it can say why there are none.
        if words.contains(where: { $0.contains(", words:\n") }) { part.words = words.joined(separator: "\n") } else { part.notes += words }
        if forms.contains(.picture), part.picture == nil {
            part.told = Self.noPicture + (part.words == nil ? "" : " Only the words go.")
        } else if part.isEmpty { part.told = "There are no words to share on this page." }
        return part
    }

    static let noPicture = "The picture can’t be sent, because Context can’t be sure that everything on it is covered."

    /// What a loop holds. `lasso` is in points of the page, from its top left.
    func circled(_ lasso: Lasso, onPage number: Int, of size: CGSize) async throws -> AskPart {
        let permit = try permit()
        var part = part(permit, scope: .circled)
        let wide = Double(size.width), high = Double(size.height)
        let left = max(0, lasso.box.minX), top = max(0, lasso.box.minY)
        let right = min(wide, lasso.box.maxX), bottom = min(high, lasso.box.maxY)
        // The loop is beside the page.
        guard right - left >= 1, bottom - top >= 1 else { return part }
        let area = PassageArea(
            page: number, x: left / wide, y: top / high, width: (right - left) / wide, height: (bottom - top) / high)
        let pieces = try await pieces(HandoverRequest(part: .region(area), forms: [.picture]), permit)
        if case .text(let opening)? = pieces.first { part.notes.append(opening) }
        for case .picture(let picture) in pieces {
            // Only what the loop holds: round it the page is white.
            part.picture = AskRegion.paint(
                picture.data, part: LassoBox(minX: left, minY: top, maxX: right, maxY: bottom), lasso: lasso, black: [], outside: .white)
        }
        // Covered over the whole file, because a label and its password can
        // stand in two passages.
        let covered: [Passage]
        do { covered = CoveredPassages(try document.passagesForAI(leaving: permit.marks)).passages } catch { throw AskStop(PagePermit.Refusal.unclear) }
        let inside = covered.filter { passage in
            passage.areas.contains {
                $0.page == number && lasso.touches(LassoBox(
                    minX: $0.x * wide, minY: $0.y * high, maxX: ($0.x + $0.width) * wide, maxY: ($0.y + $0.height) * high))
            }
        }
        if inside.isEmpty { part.notes.append("There are no words to share in this part.") } else {
            part.words = inside.map(\.text).joined(separator: "\n")
        }
        if part.picture == nil { part.told = Self.noPicture + (part.words == nil ? "" : " Only the words go.") }
        return part
    }

    private func permit() throws -> PagePermit {
        do { return try PagePermit(for: file, path: path, in: vault) } catch { throw AskStop(error) }
    }

    private func pieces(_ request: HandoverRequest, _ permit: PagePermit) async throws -> [Handover] {
        do {
            return try await maker.make(request, file: file, name: file.name, marks: permit.marks)
        } catch let error as HandoverError {
            throw AskStop(sentence: error == .marksUnclear ? PagePermit.Refusal.unclear.sentence : error.message)
        }
    }

    private func part(_ permit: PagePermit, scope: RegionRequest.Scope) -> AskPart {
        let file = file, path = path, vault = vault
        @Sendable func now() async -> PagePermit.Refusal? {
            do {
                return try PagePermit(for: file, path: path, in: vault) == permit ? nil : .changed
            } catch { return error }
        }
        // The words of all pages and of the note, so that a password in any of
        // them is one in the question too.
        let unsent = (((try? document.passagesForAI(leaving: permit.marks)) ?? []).map(\.text) + [permit.note ?? ""]).joined(separator: "\n")
        return AskPart(
            what: "PDF", scope: scope, remark: permit.note.map { PersonsNote($0).words }, unsent: unsent,
            basis: file.hash + permit.marks.ids.sorted().joined(separator: "|") + "\n" + (permit.note ?? ""),
            refusal: { await now() == nil ? nil : .privateNote },
            sentence: { error in
                guard error == .privateNote else { return error.message }
                return await now()?.sentence ?? "This part says that it is private, so nothing was sent."
            })
    }
}

extension AskStop {
    init(_ refusal: PagePermit.Refusal) { self.init(sentence: refusal.sentence) }
}

extension RegionPicture {
    init(_ picture: HandoverPicture) {
        self.init(data: picture.data, mime: picture.mimeType, width: picture.width, height: picture.height)
    }
}
