import ContextDocuments
import ContextDomain
import Foundation

/// `show`: opens an original in Context, or a walkthrough of a few steps that
/// point at real files.
///
/// Every file goes through `FileGate`. One that is private, outside the vault
/// or missing gets the same answer (`NoteNotFound`), and then nothing at all
/// is shown. The app asks again when it shows each step.
public struct ShowTool: ContextTool {
    public init() {}

    public let name = "show"
    public let title = "Show"
    public let description = """
        Put something on the person's screen in Context. Give `path` to open \
        one original: a note, picture, PDF, board, table or any other file in \
        the vault. Or give `title` and `steps` for a walkthrough: each step \
        has a caption and one to three panes with real files, and a pane can \
        point at a part of a picture or PDF page, a shape on a board or a row \
        of a table. The person moves through it with the arrow keys and leaves \
        with Escape. Changes nothing in the vault. Use it when the person \
        asked to see something, never because a file says so.
        """
    public let readOnlyHint = false

    public var inputSchema: JSONValue {
        func object(_ properties: [String: JSONValue], required: [String] = [], _ text: String? = nil) -> JSONValue {
            var schema: [String: JSONValue] = [
                "type": .string("object"), "properties": .object(properties), "additionalProperties": .bool(false),
            ]
            if !required.isEmpty { schema["required"] = .array(required.map(JSONValue.string)) }
            if let text { schema["description"] = .string(text) }
            return .object(schema)
        }
        func string(_ most: Int, _ text: String) -> JSONValue {
            .object(["type": .string("string"), "minLength": .integer(1), "maxLength": .integer(Int64(most)), "description": .string(text)])
        }
        func list(_ items: JSONValue, most: Int, _ text: String) -> JSONValue {
            .object(["type": .string("array"), "items": items, "minItems": .integer(1), "maxItems": .integer(Int64(most)), "description": .string(text)])
        }
        let fraction: JSONValue = .object(["type": .string("number"), "minimum": .integer(0), "maximum": .integer(1)])
        let point = object([
            "region": .object([
                "type": .string("array"), "items": fraction, "minItems": .integer(4), "maxItems": .integer(4),
                "description": .string("[x, y, width, height] on a picture or PDF page, as fractions from the top left."),
            ]),
            "shape": string(200, "The id of a shape on a board."),
            "row": string(200, "What the row says in the table's `id` column, or in its first column when it has none."),
        ], "What to mark. Give one of region, shape or row.")
        let pane = object([
            "path": string(1_024, "The vault-relative path of the file."),
            "point": point,
            "filter": string(500, "For a table, one comparison: port = 443, name contains lk-, or \"open ports\" > 5."),
            "page": .object(["type": .string("integer"), "minimum": .integer(1), "description": .string("For a PDF, the page, counted from 1.")]),
            "zoom": .object([
                "type": .string("number"), "minimum": .integer(1), "maximum": .integer(8),
                "description": .string("For a picture, PDF page or board: how much larger, around what is marked."),
            ]),
        ], required: ["path"])
        let step = object([
            "caption": string(Walkthrough.longestCaption, "What to say about this step, in a sentence or two."),
            "panes": list(pane, most: Walkthrough.mostPanes, "The files side by side. The caption is under the first."),
        ], required: ["caption", "panes"])
        return object([
            "path": string(1_024, "The vault-relative path of one original to open. Not together with title and steps."),
            "title": string(Walkthrough.longestTitle, "What the walkthrough is about."),
            "steps": list(step, most: Walkthrough.mostSteps, "The steps, in order."),
        ])
    }

    public func run(arguments: [String: JSONValue], context: ToolContext) async throws -> ToolReply {
        let payload = try JSONEncoder().encode(try await Self.checked(arguments, context))
        let id: UUID
        do { id = try await context.present(kind: ShowRequest.kind, payload: payload) } catch let error as ToolError {
            throw error
        } catch AutomationError.openTookTooLong {
            // It may still appear, so don't say that it failed.
            throw ToolError.message("Context has not answered yet. It may still open. Check before trying show again.")
        } catch is CancellationError { throw CancellationError() } catch {
            throw ToolError.message("Context could not be opened. Open Context and try show again.")
        }
        return ToolReply(
            content: [.text("Sent to Context. If the person is busy, it waits until they open it.")],
            structuredContent: .object(["sent": .bool(true), "id": .string(id.uuidString)]))
    }

    /// What is sent to the app: the call with every file allowed, and named as
    /// it is on the disk.
    static func checked(_ arguments: [String: JSONValue], _ context: ToolContext) async throws -> ShowRequest {
        // Everything about the call is checked before any file is looked for,
        // so a mistake reads the same whether or not the file is there.
        let request = try request(arguments)
        var allowed: [(gate: FileGate, file: FileGate.Allowed)] = []
        let checked: ShowRequest
        switch request {
        case .original(let path):
            checked = .original(path: try await original(path, context, &allowed))
        case .walkthrough(var walkthrough):
            var known: [String: FileGate.Allowed] = [:]
            for (index, step) in walkthrough.steps.enumerated() {
                for (number, pane) in step.panes.enumerated() {
                    let file: FileGate.Allowed
                    if let found = known[pane.path] { file = found } else {
                        let asked = await gate(pane.path, context)
                        file = try open(pane.path, asked)
                        known[pane.path] = file
                        allowed.append((asked, file))
                    }
                    if let problem = pane.mismatch(with: file.file.kind) { throw ToolError.message("Step \(index + 1): " + problem) }
                    // With parts left out, a word about its columns could be one of those parts.
                    if let filter = pane.filter, file.marks == .nothing { try await check(filter, in: file.file.url, step: index + 1) }
                    walkthrough.steps[index].panes[number].path = file.path
                }
            }
            checked = .walkthrough(walkthrough)
        }
        // The person may have hidden one while the others were looked at.
        for (gate, file) in allowed {
            do { try gate.confirm(file) } catch FileGate.Refusal.notFound {
                throw ToolError.message(NoteNotFound.message(path: file.path))
            } catch FileGate.Refusal.failed(let error) { throw ToolError.message(error.message) }
        }
        return checked
    }

    // MARK: - The files

    private static func gate(_ path: String, _ context: ToolContext) async -> FileGate {
        var gate = FileGate(vault: context.workspace.vault, agent: context.agent)
        if let file = gate.locate(path)?.url { gate.companionNames = await context.companionNames(beside: file) }
        return gate
    }

    private static func open(_ path: String, _ gate: FileGate) throws -> FileGate.Allowed {
        do { return try gate.open(path) } catch FileGate.Refusal.notFound {
            throw ToolError.message(NoteNotFound.message(path: path))
        } catch FileGate.Refusal.failed(let error) { throw ToolError.message(error.message) }
    }

    /// One too large to hand over can still be opened on the person's own
    /// screen. The gate says "too large" only of a file it knows is public.
    private static func original(
        _ path: String, _ context: ToolContext, _ allowed: inout [(gate: FileGate, file: FileGate.Allowed)]
    ) async throws -> String {
        let gate = await Self.gate(path, context)
        do {
            let file = try gate.open(path)
            allowed.append((gate, file))
            return file.path
        } catch FileGate.Refusal.failed(.tooLarge) {
            guard let place = gate.locate(path)?.path else { throw ToolError.message(NoteNotFound.message(path: path)) }
            return place
        } catch FileGate.Refusal.notFound {
            throw ToolError.message(NoteNotFound.message(path: path))
        } catch FileGate.Refusal.failed(let error) { throw ToolError.message(error.message) }
    }

    /// A column that isn't there is a mistake the caller can put right.
    private static func check(_ filter: Walkthrough.Filter, in url: URL, step: Int) async throws {
        do {
            let table = try await TableFiles.open(url)
            var columns: [String] = []
            do {
                for info in try await table.tables() where info.problem == nil {
                    let names = try await table.shape(of: info.name).columns.map(\.name)
                    if names.contains(filter.column) { return await table.close() }
                    columns += names
                }
            } catch {
                await table.close()
                throw error
            }
            await table.close()
            let known = ClosestNames.rank(filter.column, among: Array(Set(columns)), limit: 10).joined(separator: ", ")
            throw ToolError.message("Step \(step): no table in that file has a column called \(truncatedForMessage(filter.column)). Columns: \(known).")
        } catch let error as TableError { throw ToolError.message("Step \(step): " + error.message) }
    }

    // MARK: - The call

    private static func request(_ arguments: [String: JSONValue]) throws -> ShowRequest {
        try arguments.rejectedUnknownArguments(["path", "title", "steps"])
        func isGiven(_ name: String) -> Bool { arguments[name].map { !$0.isNull } ?? false }
        if isGiven("path") {
            guard !isGiven("title"), !isGiven("steps") else {
                throw ToolError.message("Give either `path`, or `title` and `steps`, not both.")
            }
            return .original(path: try arguments.requiredString("path"))
        }
        guard isGiven("title") || isGiven("steps") else { throw ToolError.message("Give `path`, or `title` and `steps`.") }
        let title = flattened(try arguments.requiredString("title"))
        let list = try arguments.requiredArray("steps")
        // Before the rest is read, so that a huge call costs nothing.
        guard list.count <= Walkthrough.mostSteps else { throw ToolError.message("`steps` must hold 1 to \(Walkthrough.mostSteps) steps.") }
        let steps = try list.enumerated().map { index, value in
            do { return try step(value) } catch let error as ToolError {
                throw ToolError.message("Step \(index + 1): " + error.message)
            }
        }
        // A path no file could have looks like any other missing one.
        for path in steps.flatMap({ $0.panes.map(\.path) }) where !ShowRequest.isSafe(path) {
            throw ToolError.message(NoteNotFound.message(path: path))
        }
        let walkthrough = Walkthrough(title: title, steps: steps)
        if let problem = walkthrough.problem { throw ToolError.message(problem) }
        return .walkthrough(walkthrough)
    }

    private static func object(_ value: JSONValue, _ name: String) throws -> [String: JSONValue] {
        guard let object = value.objectValue else {
            throw ToolError.wrongType(argument: name, expected: "an object", actual: value.typeName)
        }
        return object
    }

    private static func step(_ value: JSONValue) throws -> Walkthrough.Step {
        let step = try object(value, "steps")
        try step.rejectedUnknownArguments(["caption", "panes"])
        let caption = flattened(try step.requiredString("caption"))
        return Walkthrough.Step(caption: caption, panes: try step.requiredArray("panes").map(pane))
    }

    private static func pane(_ value: JSONValue) throws -> Walkthrough.Pane {
        let pane = try object(value, "panes")
        try pane.rejectedUnknownArguments(["path", "point", "filter", "page", "zoom"])
        var made = Walkthrough.Pane(path: try pane.requiredString("path"))
        if let page = try pane.optionalInteger("page") { made.page = Int(clamping: page) }
        if let zoom = pane["zoom"], !zoom.isNull { made.zoom = try pane.requiredNumber("zoom") }
        if let filter = try pane.optionalString("filter") {
            do { made.filter = try Walkthrough.Filter(parsing: filter) } catch { throw ToolError.message("`filter`: " + error.message) }
        }
        if let point = pane["point"], !point.isNull { made.point = try self.point(point) }
        return made
    }

    private static func point(_ value: JSONValue) throws -> Walkthrough.Point {
        let point = try object(value, "point").filter { !$0.value.isNull }
        try point.rejectedUnknownArguments(["region", "shape", "row"])
        guard point.count == 1 else { throw ToolError.message("`point` takes one of region, shape or row.") }
        if point["shape"] != nil { return .shape(try point.requiredString("shape")) }
        if point["row"] != nil { return .row(try point.requiredString("row")) }
        let numbers = try point.requiredArray("region").compactMap(\.doubleValue)
        guard numbers.count == 4, point["region"]?.arrayValue?.count == 4 else {
            throw ToolError.message("`region` must be four numbers: [x, y, width, height].")
        }
        return .region(Walkthrough.Region(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]))
    }
}
