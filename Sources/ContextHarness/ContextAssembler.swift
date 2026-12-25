import ContextStore
import ContextVault
import Foundation

/// A project's context, ready to hand to a harness.
public struct AssembledContext: Equatable, Sendable {
    public var project: String
    public var text: String
    /// Titles of what went in, in order.
    public var sources: [String]
    /// Things that could not be included, in words a person can act on.
    /// A private note appears here only as a count, never by title.
    public var warnings: [String]
    public var truncated: Bool
    /// How many private notes were left out. They never enter `text`
    /// (D37): not the kept-current file, not clipboard copies, not
    /// harness or router delivery, not `print_context`.
    public var privateNotesLeftOut: Int

    public init(project: String, text: String, sources: [String], warnings: [String], truncated: Bool, privateNotesLeftOut: Int = 0) {
        self.project = project
        self.text = text
        self.sources = sources
        self.warnings = warnings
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
/// private or unreadable text source never enters the output; only a
/// count in `warnings` says something was left out. Non-text documents
/// contribute only their file name as an attachment placeholder.
public struct ContextAssembler: Sendable {
    /// Upper bound on assembled characters. The live context always fits
    /// first; documents fill what is left in order.
    public var budget: Int
    /// True when bytes must be treated as private. Defaults to the
    /// shared `NotePrivacy` check; unreadable bytes are private there.
    public var isPrivate: @Sendable (Data) -> Bool

    public init(budget: Int = 60_000, isPrivate: @escaping @Sendable (Data) -> Bool = NotePrivacy.isPrivate(data:)) {
        self.budget = budget
        self.isPrivate = isPrivate
    }

    static let textExtensions: Set<String> = ["md", "markdown", "txt"]

    public func assemble(
        _ project: ProjectFiles,
        connectors: [String: any VaultConnector] = [:]
    ) async -> AssembledContext {
        var sources: [String] = []
        var warnings: [String] = []
        var sections: [(title: String, body: String)] = []
        var privateLeftOut = 0

        // The live context: read once, check those bytes, include only
        // the text decoded from them.
        var live = ""
        var liveLeftOut = false
        if let data = try? Data(contentsOf: project.contextFile), !isPrivate(data),
           let text = Self.decode(data) {
            live = MarkdownDocument(parsing: text).body.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            privateLeftOut += 1
            liveLeftOut = true
        }
        if live.isEmpty, !liveLeftOut { warnings.append("The live context is empty.") }

        for url in project.documents() {
            let title = url.deletingPathExtension().lastPathComponent
            guard Self.textExtensions.contains(url.pathExtension.lowercased()) else {
                sections.append((title, "_Attached file: \(url.lastPathComponent) (not text, not included)._"))
                continue
            }
            guard let data = try? Data(contentsOf: url), !isPrivate(data),
                  let text = Self.decode(data) else {
                privateLeftOut += 1
                continue
            }
            sections.append((title, MarkdownDocument(parsing: text).body))
        }

        for reference in project.manifest().references {
            guard let connector = connectors[reference.ref.vaultID] else {
                warnings.append("“\(reference.title)” is in a vault that isn't linked anymore.")
                continue
            }
            do {
                let note = try await connector.read(reference.ref)
                // The linked note's own text decides (D37).
                if isPrivate(Data(note.document.text.utf8)) {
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

        if privateLeftOut > 0 {
            warnings.append(privateLeftOut == 1 ? "1 private note left out." : "\(privateLeftOut) private notes left out.")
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
        return AssembledContext(project: project.name, text: text, sources: sources, warnings: warnings, truncated: truncated, privateNotesLeftOut: privateLeftOut)
    }

    private static func decode(_ data: Data) -> String? {
        String(validating: data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data, as: UTF8.self)
    }
}
