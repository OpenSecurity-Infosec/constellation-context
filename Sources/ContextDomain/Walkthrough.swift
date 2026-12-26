import Foundation

/// What an AI asked Context to put on the screen: one original, or a few steps
/// that each point at real files. It is the payload of a `DisplayEnvelope`
/// whose kind is `walkthrough`.
///
/// Paths are relative to the vault. They were allowed when this was made, and
/// the app asks again each time it shows one.
public enum ShowRequest: Codable, Sendable, Equatable {
    public static let kind = "walkthrough"

    case original(path: String)
    case walkthrough(Walkthrough)

    /// Nil for anything damaged or out of bounds, whoever wrote it.
    public init?(payload: Data) {
        guard let request = try? JSONDecoder().decode(ShowRequest.self, from: payload) else { return nil }
        switch request {
        case .original(let path): guard Self.isSafe(path) else { return nil }
        case .walkthrough(let walkthrough): guard walkthrough.problem == nil else { return nil }
        }
        self = request
    }

    /// Any file, unlike `NotePath.isSafe`: relative, and no part that is empty
    /// or begins with a dot, so it can't leave the vault or name a hidden folder.
    public static func isSafe(_ path: String) -> Bool {
        guard !path.isEmpty, path.utf8.count <= 4_096, !path.contains("\0") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
    }
}

public struct Walkthrough: Codable, Sendable, Equatable {
    public struct Step: Codable, Sendable, Equatable {
        public var caption: String
        public var panes: [Pane]

        public init(caption: String, panes: [Pane]) { (self.caption, self.panes) = (caption, panes) }
    }

    public struct Pane: Codable, Sendable, Equatable {
        public var path: String
        public var point: Point?
        public var filter: Filter?
        /// Counted from 1.
        public var page: Int?
        public var zoom: Double?

        public init(path: String, point: Point? = nil, filter: Filter? = nil, page: Int? = nil, zoom: Double? = nil) {
            (self.path, self.point, self.filter, self.page, self.zoom) = (path, point, filter, page, zoom)
        }
    }

    public enum Point: Codable, Sendable, Equatable {
        case region(Region)
        /// A shape's id on a board.
        case shape(String)
        /// What a row says in its `id` column, or in its first column.
        case row(String)
    }

    /// Fractions of the picture or page, from the top left.
    public struct Region: Codable, Sendable, Equatable {
        public var x, y, width, height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            (self.x, self.y, self.width, self.height) = (x, y, width, height)
        }

        /// A sum such as 0.7 + 0.3 may round to a hair over 1.
        var isOnPage: Bool {
            x >= 0 && y >= 0 && width >= 0.001 && height >= 0.001 && x + width <= 1.000_001 && y + height <= 1.000_001
        }
    }

    /// One comparison. It is never a query: the table readers bind the value.
    public struct Filter: Codable, Sendable, Equatable {
        public enum Comparison: String, Codable, Sendable { case contains, isEqual, greaterThan, lessThan }
        public struct Mistake: Error, Equatable { public let message: String }

        public var column: String
        public var comparison: Comparison
        public var value: String

        public static let longestValue = 200

        public init(column: String, comparison: Comparison, value: String) {
            (self.column, self.comparison, self.value) = (column, comparison, value)
        }

        public var words: String {
            switch comparison {
            case .contains: "\(column) contains \(value)"
            case .isEqual: "\(column) is \(value)"
            case .greaterThan: "\(column) more than \(value)"
            case .lessThan: "\(column) less than \(value)"
            }
        }
    }

    public var title: String
    public var steps: [Step]

    public init(title: String, steps: [Step]) { (self.title, self.steps) = (title, steps) }

    public static let mostSteps = 20
    public static let mostPanes = 3
    public static let longestTitle = 120
    public static let longestCaption = 600
    public static let zooms = 1.0...8.0

    /// The first thing wrong with it, for whoever made it. Names no file.
    public var problem: String? {
        func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }
        guard !isBlank(title), title.count <= Self.longestTitle else { return "`title` must be 1 to \(Self.longestTitle) characters." }
        guard (1...Self.mostSteps).contains(steps.count) else { return "`steps` must hold 1 to \(Self.mostSteps) steps." }
        for (index, step) in steps.enumerated() {
            let place = "Step \(index + 1): "
            guard !isBlank(step.caption), step.caption.count <= Self.longestCaption else {
                return place + "`caption` must be 1 to \(Self.longestCaption) characters."
            }
            guard (1...Self.mostPanes).contains(step.panes.count) else { return place + "`panes` must hold 1 to \(Self.mostPanes) panes." }
            for pane in step.panes { if let problem = pane.problem { return place + problem } }
        }
        return nil
    }
}

extension Walkthrough.Pane {
    var problem: String? {
        guard ShowRequest.isSafe(path) else { return "`path` must be a vault-relative path." }
        if let page, page < 1 { return "`page` is counted from 1." }
        if let zoom, !Walkthrough.zooms.contains(zoom) { return "`zoom` must be from 1 to 8." }
        if let filter {
            guard !filter.column.isEmpty, filter.column.count <= 200, !filter.value.isEmpty,
                  filter.value.count <= Walkthrough.Filter.longestValue else {
                return "`filter` needs a column and a value of at most \(Walkthrough.Filter.longestValue) characters."
            }
        }
        switch point {
        case .region(let region)? where !region.isOnPage:
            return "`region` must be [x, y, width, height] as fractions from 0 to 1, measured from the top left."
        case .shape(let id)?, .row(let id)?:
            if id.isEmpty || id.count > 200 { return "`shape` and `row` must be 1 to 200 characters." }
        default: break
        }
        return nil
    }

    /// Why this pane can't be shown for a file of `kind`, or nil.
    public func mismatch(with kind: DocumentKind) -> String? {
        if kind == .other { return "This kind of file can't be in a walkthrough. Open it alone, with `path`." }
        if case .region? = point, kind != .image, kind != .pdf { return "`region` works on a picture or a PDF page." }
        if case .shape? = point, kind != .board { return "`shape` works on a board." }
        if case .row? = point, kind != .table { return "`row` works on a table." }
        if filter != nil, kind != .table { return "`filter` works on a table." }
        if page != nil, kind != .pdf { return "`page` works on a PDF." }
        if zoom != nil, ![.image, .pdf, .board].contains(kind) { return "`zoom` works on a picture, a PDF page or a board." }
        return nil
    }
}

extension Walkthrough.Filter {
    /// Reads `port = 443`, `"open ports" > 5` or `name contains lk-`.
    public init(parsing text: String) throws(Mistake) {
        let help = "Write one comparison, such as port = 443, name contains lk- or \"open ports\" > 5. Put quotes round a value with other signs in it."
        var rest = text.trimmingCharacters(in: .whitespaces)[...]
        var column = ""
        if rest.first == "\"" {
            guard let end = rest.dropFirst().firstIndex(of: "\"") else { throw Mistake(message: help) }
            column = String(rest[rest.index(after: rest.startIndex)..<end])
            rest = rest[rest.index(after: end)...].drop(while: \.isWhitespace)
        } else {
            let sign = rest.firstIndex { "=<>!".contains($0) }
            let word = rest.range(of: " contains ", options: .caseInsensitive)?.lowerBound
            guard let start = [sign, word].compactMap(\.self).min() else { throw Mistake(message: help) }
            column = rest[..<start].trimmingCharacters(in: .whitespaces)
            rest = rest[start...].drop(while: \.isWhitespace)
        }
        let comparison: Comparison
        if rest.lowercased().hasPrefix("contains ") {
            comparison = .contains
            rest = rest.dropFirst(9)
        } else {
            switch rest.popFirst() {
            case "=": comparison = .isEqual
            case ">": comparison = .greaterThan
            case "<": comparison = .lessThan
            default: throw Mistake(message: help)
            }
        }
        var value = rest.trimmingCharacters(in: .whitespaces)
        if value.count >= 2, value.first == "\"", value.last == "\"" {
            value = String(value.dropFirst().dropLast())
            // "a" or "b" is two values.
            guard !value.contains("\"") else { throw Mistake(message: help) }
        } else {
            // More than one condition, or a query. Neither means what it says here.
            let words = value.lowercased().split(whereSeparator: \.isWhitespace)
            guard !value.contains(where: { "=<>!;\"".contains($0) }), !words.contains("and"), !words.contains("or") else {
                throw Mistake(message: help)
            }
        }
        guard !column.isEmpty, column.count <= 200, !value.isEmpty, value.count <= Self.longestValue else { throw Mistake(message: help) }
        self.init(column: column, comparison: comparison, value: value)
    }
}
