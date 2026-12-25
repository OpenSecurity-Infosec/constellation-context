import Foundation

/// A pad's index as JSON. Written here and not by `JSONEncoder`, which takes
/// 100 ms for ten thousand notes, and each new note writes it.
enum NoteIndexFile {
    static func data(_ index: NoteStore.Index) -> Data {
        var out: [UInt8] = []
        out.reserveCapacity(index.notes.count * 220 + 64)
        func put(_ text: StaticString) { out.append(contentsOf: UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount)) }
        func quote(_ text: String) {
            out.append(0x22)
            for unit in text.utf8 {
                switch unit {
                case 0x22, 0x5C: out += [0x5C, unit]
                case 0..<0x20: out += Array(String(format: "\\u%04x", unit).utf8)
                default: out.append(unit)
                }
            }
            out.append(0x22)
        }
        func put(named name: StaticString, _ date: Date?) {
            guard let date else { return }
            put(",\n      \"")
            put(name)
            put("\" : \"")
            time(date, &out)
            out.append(0x22)
        }
        put("{\n  \"notes\" : {")
        var isFirst = true
        for (path, record) in index.notes.sorted(by: { $0.key < $1.key }) {
            if isFirst { put("\n    ") } else { put(",\n    ") }
            isFirst = false
            quote(path)
            put(" : {\n      \"id\" : ")
            quote(record.id.uuidString)
            put(named: "createdAt", record.createdAt)
            put(named: "trashedAt", record.trashedAt)
            put(named: "expiresAt", record.expiresAt)
            put("\n    }")
        }
        put("\n  },\n  \"version\" : ")
        out += Array(String(index.version).utf8)
        put("\n}")
        return Data(out)
    }

    static func index(_ data: Data) -> NoteStore.Index? {
        guard let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let notes = top["notes"] as? [String: [String: String]] else {
            return try? JSONDecoder.iso.decode(NoteStore.Index.self, from: data)
        }
        var index = NoteStore.Index()
        index.version = top["version"] as? Int ?? 1
        index.notes.reserveCapacity(notes.count)
        for (path, record) in notes {
            guard let id = record["id"].flatMap(UUID.init(uuidString:)) else { continue }
            index.notes[path] = .init(
                id: id, createdAt: record["createdAt"].flatMap(date), trashedAt: record["trashedAt"].flatMap(date),
                expiresAt: record["expiresAt"].flatMap(date)
            )
        }
        return index
    }

    // MARK: - Dates, as `2026-12-25T10:00:00Z`

    private static func time(_ date: Date, _ out: inout [UInt8]) {
        let seconds = Int(date.timeIntervalSince1970.rounded(.down))
        let day = (seconds >= 0 ? seconds : seconds - 86_399) / 86_400, rest = seconds - day * 86_400
        // Days to a date in the Gregorian calendar, counted from 1 March 0000.
        let z = day + 719_468, era = (z >= 0 ? z : z - 146_096) / 146_097, inEra = z - era * 146_097
        let yearOfEra = (inEra - inEra / 1460 + inEra / 36_524 - inEra / 146_096) / 365
        let inYear = inEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100), shifted = (5 * inYear + 2) / 153
        let month = shifted < 10 ? shifted + 3 : shifted - 9, year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        func digits(_ value: Int, _ count: Int) {
            var divisor = count == 4 ? 1000 : 10
            while divisor > 0 {
                out.append(UInt8(48 + abs(value) / divisor % 10))
                divisor /= 10
            }
        }
        digits(year, 4); out.append(0x2D); digits(month, 2); out.append(0x2D); digits(inYear - (153 * shifted + 2) / 5 + 1, 2)
        out.append(0x54); digits(rest / 3600, 2); out.append(0x3A); digits(rest / 60 % 60, 2); out.append(0x3A); digits(rest % 60, 2); out.append(0x5A)
    }

    private static func date(_ text: String) -> Date? {
        let units = Array(text.utf8)
        guard units.count == 20, units[19] == 0x5A else { return try? Date(text, strategy: .iso8601) }
        func number(_ range: Range<Int>) -> Int { units[range].reduce(0) { $0 * 10 + Int($1) - 48 } }
        let month = number(5..<7), year = number(0..<4) - (month <= 2 ? 1 : 0), era = year / 400, yearOfEra = year - era * 400
        let inYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + number(8..<10) - 1
        let day = era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + inYear - 719_468
        return Date(timeIntervalSince1970: Double(day * 86_400 + number(11..<13) * 3600 + number(14..<16) * 60 + number(17..<19)))
    }
}
