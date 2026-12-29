import Foundation

/// The rows of a table that has passwords in it. A cell says nothing of what it
/// is, so the name of its column does: no cell of a column that is named for a
/// secret is sent, in any row, and those of a row that is named so aren't either.
enum FillInTable {
    /// The cells of a row in the order of their columns, empty ones too. A "|"
    /// inside of a link, of code or behind a "\" parts nothing.
    static func cells(_ line: String) -> [String] {
        var out: [String] = [], cell = "", link = 0, isCode = false, last: Character = " "
        for letter in line.trimmingCharacters(in: .whitespaces).dropFirst() {
            if letter == "[", last == "[" { link += 1 }
            if letter == "]", last == "]" { link = max(0, link - 1) }
            if letter == "`" { isCode.toggle() }
            if letter == "|", last != "\\", link == 0, !isCode { out.append(cell); cell = "" } else { cell.append(letter) }
            last = letter
        }
        if !cell.allSatisfy(\.isWhitespace) { out.append(cell) }
        return out.map { LensText.plain($0) }
    }

    /// The columns that hold a secret: "Password", "PIN", "Code", and the second
    /// of "Door" and "Code".
    static func columns(_ names: [String], _ rules: TextGuard) -> Set<Int> {
        let own = Set(names.indices.filter { !names[$0].isEmpty && rules.speaks(of: names[$0] + ":") })
        guard own.isEmpty else { return own }
        guard rules.speaks(of: names.joined(separator: " ")) else { return Set(names.indices.filter { !names[$0].isEmpty && rules.speaks(of: "What's the \(names[$0])?") }) }
        return Set(names.indices.filter { i in !rules.speaks(of: names.indices.filter { $0 != i }.map { names[$0] }.joined(separator: " ")) })
    }

    /// What a row says without its secrets, or nil when nothing is left of it,
    /// and what those are. The names of the columns themselves say too much.
    static func read(_ cells: [String], names: [String], secret: Set<Int>, _ rules: TextGuard) -> (words: String?, values: [String]) {
        if let label = cells.indices.first(where: { !secret.contains($0) && cells[$0].split(separator: " ").count < 6 && (rules.speaks(of: cells[$0]) || $0 + 1 < cells.count && rules.speaks(of: cells[$0] + ": " + cells[$0 + 1])) }), cells != names {
            return (nil, cells[(label + 1)...].flatMap { values($0, rules) })
        }
        guard !secret.isEmpty else { return (cells.filter { !$0.isEmpty }.joined(separator: " | "), []) }
        guard cells != names else { return (nil, []) }
        // Behind the last column a cell too many belongs to it.
        let isSecret = { secret.contains($0) || $0 >= names.count }, rest = cells.indices.filter { !isSecret($0) && !cells[$0].isEmpty }.map { cells[$0] }.joined(separator: " | ")
        return (rest.isEmpty ? nil : rest, cells.indices.filter(isSecret).flatMap { values(cells[$0], rules) })
    }

    /// "hollyhock", and both in "hollyhock (guests)". "None" and "ask Kari" are
    /// no secrets.
    private static func values(_ cell: String, _ rules: TextGuard) -> [String] {
        let first = cell.split { "(,;/".contains($0) }.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "", start = "password: "
        guard let word = first.split(separator: " ").first, rules.coverShapes(start + word) != start + word else { return [] }
        return first == cell ? [cell] : [cell, first]
    }

    /// The secrets in the tables of a note, whose rows are never sent.
    static func values(in note: String, _ rules: TextGuard) -> [String] {
        var out: [String] = [], names: [String] = [], secret: Set<Int> = []
        for line in FillInPage.lines(note).map(\.text) {
            guard line.drop(while: { $0 == " " }).first == "|" else { names = []; continue }
            let cells = cells(line)
            if names.isEmpty { (names, secret) = (cells, columns(cells, rules)) }
            out += read(cells, names: names, secret: secret, rules).values
        }
        return out
    }

    /// The passages without the cells that hold one, and what was in those.
    static func withoutSecrets(_ passages: [FillInPassage], _ rules: TextGuard) -> (passages: [FillInPassage], values: [String]) {
        var out: [FillInPassage] = [], values: [String] = [], known: [[String]: Set<Int>] = [:]
        for var passage in passages {
            guard !passage.cells.isEmpty else { out.append(passage); continue }
            let secret = known[passage.columns] ?? columns(passage.columns, rules)
            known[passage.columns] = secret
            let row = read(passage.cells, names: passage.columns, secret: secret, rules)
            values += row.values
            guard let words = row.words else { continue }
            if !secret.isEmpty { passage.words = words }
            out.append(passage)
        }
        return (out, values)
    }
}
