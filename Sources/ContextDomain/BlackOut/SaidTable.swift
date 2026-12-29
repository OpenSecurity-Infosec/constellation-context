/// A table with a column of passwords. A cell says nothing of what it is, so
/// the name of its column does. `SecretScanner` knows "Password"; this is for
/// "Pass" beside "User", "Building code" and "Zugangscode Garage".
enum SaidTable {
    /// The cells to hide in the table whose first row is `first`, one word each.
    /// `next` gives the row below.
    static func cells(_ b: [UInt8], from first: Range<Int>, _ next: (Int) -> Range<Int>?) -> [Range<Int>] {
        let names = split(b, first).map { name in SecretSaid.words(b, name).map(\.text).joined(separator: " ") }
        let hasUser = names.contains { $0.split(separator: " ").contains { SecretTalk.users.contains(String($0)) } }
        // "Token" is a word of many meanings, also there.
        let secret = names.indices.filter { i in
            let name = names[i].split(separator: " ").map(String.init).filter { !SecretTalk.loose.contains($0) && !SecretTalk.keys.contains($0) }
            return !name.isEmpty && SecretTalk((hasUser ? "user " : "") + name.joined(separator: " ") + ":").isSure
        }
        guard !secret.isEmpty else { return [] }
        var words: [Int: [SecretSaid.Word]] = [:], isUnsure: Set<Int> = [], judge = SaidWords.Judge(), end = first.upperBound
        while let row = next(end) {
            end = row.upperBound
            let cells = split(b, row)
            for column in secret where column < cells.count {
                let cell = SecretSaid.words(b, cells[column])
                guard let word = cell.first, !word.isMark, !word.text.allSatisfy({ $0 == "-" || $0 == ":" }) else { continue }
                let isWord = word.text.allSatisfy(\.isLetter), isAlone = cell.count == 1 || word.next != .none
                // "Yes", "required", "ask Kari": this column says something else.
                if isWord, !isAlone || !judge.isOne(String(decoding: b[word.range], as: UTF8.self)) { isUnsure.insert(column) } else if isAlone { words[column, default: []].append(word) }
            }
        }
        var out: [Range<Int>] = []
        for (column, words) in words.sorted(by: { $0.key < $1.key }) {
            for word in words where !(word.text.allSatisfy(\.isLetter) && isUnsure.contains(column)) && judge.isOne(String(decoding: b[word.range], as: UTF8.self)) { out.append(word.range) }
        }
        return out
    }

    /// Between "|" and "|", but not at "\|".
    private static func split(_ b: [UInt8], _ row: Range<Int>) -> [Range<Int>] {
        var out: [Range<Int>] = [], start: Int?
        for i in row where b[i] == 124 && (i == row.lowerBound || b[i - 1] != 92) {
            if let start { out.append(start..<i) }
            start = i + 1
        }
        if let start, b[start..<row.upperBound].contains(where: { $0 > 32 }) { out.append(start..<row.upperBound) }
        return out
    }
}
