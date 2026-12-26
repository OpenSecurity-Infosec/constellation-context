import ContextDomain
import ContextStore
import ContextVault
import Foundation

/// A project's context, ready to hand to a harness.
///
/// Passwords, keys and tokens are blacked out in all of it when it is made, so
/// no copy, file, harness, router or log can be given words that were not checked.
public struct AssembledContext: Equatable, Sendable {
    public private(set) var project: String
    /// What an AI gets. It says so itself when something was blacked out.
    public private(set) var text: String
    /// How many different passwords, keys and tokens were blacked out.
    public private(set) var blackedOut: Int
    /// Titles of what went in, in order.
    public private(set) var sources: [String]
    /// Things that could not be included, in words a person can act on.
    /// A private note appears here only as a count, never by title.
    public fileprivate(set) var warnings: [String]
    public var truncated: Bool
    /// How many private notes were left out. They never enter `text`
    /// (D37): not the kept-current file, not clipboard copies, not
    /// harness or router delivery, not `print_context`.
    public var privateNotesLeftOut: Int
    /// Why there is no pack at all. `text` is then one plain sentence, which
    /// is all that anybody gets.
    public private(set) var withheld: Withheld?

    public enum Withheld: Equatable, Sendable {
        /// The whole project is in a folder the person keeps from AIs.
        case hidden
        /// Nobody knows what the person keeps from AIs.
        case unknown

        var sentence: String {
            switch self {
            case .hidden: "This project is kept from AIs, so there is no context to give."
            case .unknown: HiddenListError.message
            }
        }
    }

    init(project: String, withheld: Withheld) {
        self.init(project: project, text: withheld.sentence, sources: [], warnings: [withheld == .unknown ? HiddenListError.messageForPerson : withheld.sentence], truncated: false)
        self.withheld = withheld
    }

    public init(project: String, text: String, sources: [String], warnings: [String], truncated: Bool, privateNotesLeftOut: Int = 0) {
        self.project = BlackOut.cover(project).text
        let covered = BlackOut.cover(text)
        blackedOut = covered.count
        self.text = covered.text + (BlackOut.line(covered.count).map { "\n---\n\n\($0)\n" } ?? "")
        self.sources = sources.map { BlackOut.cover($0).text }
        self.warnings = warnings.map { BlackOut.cover($0).text }
        self.truncated = truncated
        self.privateNotesLeftOut = privateNotesLeftOut
    }

    /// The count-only warning for private notes left out, if any.
    public var privateLeftOutWarning: String? {
        guard privateNotesLeftOut > 0 else { return nil }
        return privateNotesLeftOut == 1
            ? "1 private note left out."
            : "\(privateNotesLeftOut) private notes left out."
    }
}

/// Builds one Markdown prompt from a project's live context, its `docs/`
/// files, and its linked-vault references. Frontmatter is dropped (it is
/// metadata, not context); bodies are included verbatim.
///
/// Privacy (D37): the check runs here, on the very bytes about to be
/// included, before the budget — for the live context, each text
/// document, and each linked-vault note (whose own text decides). A
/// private or unreadable text source, or one the person keeps from AIs by a
/// tag or a folder (`HiddenFromAIs`), never enters the output; only a
/// count in `warnings` says something was left out. Non-text documents
/// contribute only their file name as an attachment placeholder.
///
/// A file's companion counts too (`CompanionRule`): it can make the file
/// private, which is counted the same way, or leave parts of it out. A
/// companion itself is never included, because it says what was left out.
///
/// A pack marked Client data goes only to the AIs it lists. Say who it is for
/// with `ai`; without a name, as for the kept-current file that any AI can
/// read, such a pack is left out and counted like a private note.
///
/// What is left is checked for passwords and keys last, as one text, when
/// the `AssembledContext` is made.
public struct ContextAssembler: Sendable {
    /// Upper bound on assembled characters. The live context always fits
    /// first; documents fill what is left in order.
    public var budget: Int

    public init(budget: Int = 60_000) {
        self.budget = budget
    }

    /// Something to tell the person; nothing is missing from the pack.
    public static let emptyLiveContext = "The live context is empty."

    static let textExtensions: Set<String> = ["md", "markdown", "txt"]

    public func assemble(
        _ project: ProjectFiles,
        connectors: [String: any VaultConnector] = [:],
        ai: String? = nil
    ) async -> AssembledContext {
        guard let hidden = try? project.vault.hiddenFromAIs() else { return AssembledContext(project: project.name, withheld: .unknown) }
        // Missing isn't hidden: that has always been an empty pack.
        if FileManager.default.fileExists(atPath: project.folder.path), hidden.hides(at: project.folder) {
            return AssembledContext(project: project.name, withheld: .hidden)
        }
        var sources: [String] = []
        var warnings: [String] = []
        var sections: [(title: String, body: String)] = []
        var privateLeftOut = 0
        let names = CompanionNames()
        let rule = CompanionRule(vault: project.vault) { names.names(in: $0) }

        // The live context: read once, check those bytes, include only
        // the text decoded from them.
        var live = ""
        var liveLeftOut = false
        if !FileManager.default.fileExists(atPath: project.contextFile.path) {
            // Nothing written yet: empty, not private.
        } else if let data = try? Data(contentsOf: project.contextFile), let text = await Self.text(of: project.contextFile, data, rule, hidden, ai),
                  !Companion.isCompanion(text) {
            live = MarkdownDocument(parsing: text).body.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            privateLeftOut += 1
            liveLeftOut = true
        }
        if live.isEmpty, !liveLeftOut { warnings.append(Self.emptyLiveContext) }

        for url in project.documents() {
            let title = url.deletingPathExtension().lastPathComponent
            guard Self.textExtensions.contains(url.pathExtension.lowercased()) else {
                guard !hidden.hides(at: url), !Self.saysHidden(url, hidden), Self.mayBeNamed(url, rule) else {
                    privateLeftOut += 1
                    continue
                }
                sections.append((title, "_Attached file: \(url.lastPathComponent) (not text, not included)._"))
                continue
            }
            guard let data = try? Data(contentsOf: url), let text = await Self.text(of: url, data, rule, hidden, ai) else {
                privateLeftOut += 1
                continue
            }
            // Not a document of the project, so nobody misses it.
            if Companion.isCompanion(text) { continue }
            sections.append((title, MarkdownDocument(parsing: text).body))
        }

        for reference in project.manifest().references {
            guard let connector = connectors[reference.ref.vaultID] else {
                warnings.append("“\(reference.title)” is in a vault that isn't linked anymore.")
                continue
            }
            do {
                let note = try await connector.read(reference.ref)
                // The linked note's own text decides (D37), and its place if
                // it has one: a linked vault may lie in a hidden folder.
                if hidden.hides(data: Data(note.document.text.utf8)) || !Self.mayOpenPack(note.document.text, ai) || connector.file(of: reference.ref).map(hidden.hides(at:)) == true {
                    privateLeftOut += 1
                    continue
                }
                sections.append(("\(note.title) (\(connector.displayName))", note.document.body))
            } catch let error as VaultError {
                warnings.append("“\(reference.title)”: \(error.message)")
            } catch {
                warnings.append("“\(reference.title)” couldn't be read.")
            }
        }

        var text = "# \(project.name)\n\n" + (live.isEmpty ? "" : live + "\n")
        if !liveLeftOut { sources.append("Live context") }
        var truncated = false
        for section in sections {
            let block = "\n---\n\n## \(section.title)\n\n" + section.body.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
            if text.count + block.count > budget {
                truncated = true
                warnings.append("Left out “\(section.title)” and anything after it to stay under \(budget) characters.")
                break
            }
            text += block
            sources.append(section.title)
        }
        var assembled = AssembledContext(project: project.name, text: text, sources: sources, warnings: warnings, truncated: truncated, privateNotesLeftOut: privateLeftOut)
        if let warning = assembled.privateLeftOutWarning { assembled.warnings.append(warning) }
        return assembled
    }

    /// What an AI may read of a text file, or nil when that is nothing.
    private static func text(of file: URL, _ data: Data, _ rule: CompanionRule, _ hidden: HiddenFromAIs, _ ai: String?) async -> String? {
        guard !hidden.hides(file, data), let text = decode(data), mayOpenPack(text, ai) else { return nil }
        switch rule.verdict(for: file, bytes: data) {
        case .whole: return text
        case .parts(let ids, let hash):
            // Throws unless the file still has that hash and every mark fits.
            guard let opened = try? await DocumentRegistry.standard.open(file), !opened.isNameOnly else { return nil }
            return try? opened.textForAI(leaving: LeaveOut(ids: ids, sourceHash: hash))
        case .unclear, .hidden: return nil
        }
    }

    /// False only for a pack marked Client data that does not list `ai`.
    private static func mayOpenPack(_ text: String, _ ai: String?) -> Bool {
        guard let pack = PackManifest(parsing: text), pack.clientData else { return true }
        return pack.lists(ai)
    }

    /// A table or a script is text too, and can carry a tag. Other kinds have
    /// a zero byte early on; what is written in those isn't looked at here.
    private static func saysHidden(_ file: URL, _ hidden: HiddenFromAIs) -> Bool {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), !data.prefix(8_192).contains(0), let text = decode(data) else { return false }
        return hidden.hides(text: text)
    }

    private static func mayBeNamed(_ file: URL, _ rule: CompanionRule) -> Bool {
        // Marks for another version hide the name too: only the hash
        // tells, so a companion with marks gets the verdict below.
        if rule.isKnownPublic(file), !rule.hasLeaveOutMarks(for: file) { return true }
        // Some companion here has lost its file. The hash tells whether it is this one.
        guard rule.noneIsPrivate(for: file), let hash = try? DocumentFile(reading: file).hash else { return false }
        return switch rule.verdict(for: file, hash: hash) {
        case .whole, .parts: true
        case .unclear, .hidden: false
        }
    }

    private static func decode(_ data: Data) -> String? {
        String(validating: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, as: UTF8.self)
    }
}
