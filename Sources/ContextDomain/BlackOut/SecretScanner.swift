/// Finds the secrets in a text. Bytes only and no patterns, so nothing in a
/// hostile text can make it slow: every look ahead is remembered (`Ahead`) or
/// stops after a fixed number of bytes.
///
/// The bytes are UTF-8 with look-alikes made plain first: curly quotes, wide
/// letters and odd spaces become ASCII, and marks nobody can see are dropped.
struct SecretScanner {
    private let b: UnsafeBufferPointer<UInt8>
    private var found: [Range<Int>] = []
    /// Everything before this is in `found` already.
    private var coveredTo = 0
    private var lineEnds = Ahead(), runEnds = Ahead(), slashes = Ahead(), signs = Ahead(), tags = Ahead(), keyEnds = Ahead()
    /// The label read last. The space, the "is" and the value ask for the same.
    private var known: (end: Int, floor: Int, label: Label?) = (-1, 0, nil)
    /// Reused for every label.
    private var squashed: [UInt8] = [], starts: [Bool] = []
    /// `name: DB_PASSWORD`, waiting for its `value: …`.
    private var named: (kind: SecretShapes.Kind, end: Int)?

    /// Where a label may end, so that most of a text is never read for one.
    private var hints: LabelHints

    private init(_ bytes: UnsafeBufferPointer<UInt8>) { b = bytes; hints = LabelHints(bytes) }

    /// The bytes with look-alikes made plain, as the scanner sees them.
    static func plain(_ text: String) -> [UInt8] {
        let bytes = Array(text.utf8)
        return bytes.withUnsafeBufferPointer { PlainBytes($0)?.bytes } ?? bytes
    }

    /// Ranges of UTF-8 offsets, in order and apart from each other.
    static func scan(_ bytes: UnsafeBufferPointer<UInt8>) -> [Range<Int>] {
        guard let plain = PlainBytes(bytes) else {
            var scanner = SecretScanner(bytes)
            return scanner.run()
        }
        return plain.bytes.withUnsafeBufferPointer { buffer in
            var scanner = SecretScanner(buffer)
            return scanner.run().map { Int(plain.origins[$0.lowerBound])..<Int(plain.origins[$0.upperBound]) }
        }
    }

    static func isSecret(value: String, label: String) -> Bool {
        let all = Array(label.utf8) + [58] + Array(value.utf8), start = label.utf8.count + 1
        return all.withUnsafeBufferPointer { bytes in
            let plain = PlainBytes(bytes)
            return (plain?.bytes ?? all).withUnsafeBufferPointer { buffer in
                var scanner = SecretScanner(buffer)
                let from = plain?.origins.firstIndex { $0 >= start } ?? start
                guard from <= buffer.count, from > 0, let label = scanner.label(before: from - 1) else { return false }
                return scanner.wholeIsSecret(scanner.trimmed(from..<buffer.count, from: from), label)
            }
        }
    }

    // MARK: - The pass

    private mutating func run() -> [Range<Int>] {
        guard b.count >= 4 else { return [] }
        lines()
        coveredTo = 0
        var at = 0
        var before: UInt8 = 10
        while at < b.count {
            let byte = b[at]
            var next = at + 1
            let isStart = !Self.isAlnum(before)
            // "密码是x": no space, or one after a word that isn't ASCII.
            if byte < 128, byte != 32, byte != 58, byte != 61, before >= 128 || before == 32 && at > 1 && b[at - 2] >= 128, at >= coveredTo { native(at) }
            switch byte {
            case 58, 61: // : =
                if at >= coveredTo {
                    if byte == 58, at + 2 < b.count, b[at + 1] == 47, b[at + 2] == 47 { address(at + 3) } else { labelled(at) }
                }
            case 62: if at >= coveredTo { element(at) } // >
            case 40, 44: if at >= coveredTo { argument(at) } // ( ,
            case 45: // -
                if before != 45, let end = keyBlock(at) { next = end } else if before == 32, at >= coveredTo {
                    if at + 1 < b.count, b[at + 1] == 32 { stated(at, valueAt: at + 2) } else { flag(at) }
                }
            case 32, 9: if at >= coveredTo, at == 0 || !Self.isBlank(b[at - 1]) { spaced(at) }
            case 39: if at >= coveredTo, matches(at, "'s ") { stated(at, valueAt: at + 3) }
            default:
                if let end = token(at, isStart: isStart) { next = end } else if isStart {
                    switch byte | 0x20 {
                    case 98: bearerOrBasic(at) // b
                    case 105, 119, 108, 101, 116, 97, 115, 102, 99, 0xE3: if Self.isBlank(before), at >= coveredTo { linked(at) } // i w l e t a s f c é
                    case 48...57: if let end = telegram(at) { next = end }
                    default: break
                    }
                }
            }
            before = b[next - 1]
            at = next
        }
        found.sort { ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound) }
        var merged: [Range<Int>] = []
        for range in found {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else { merged.append(range) }
        }
        return merged
    }

    private mutating func add(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        found.append(range)
        coveredTo = max(coveredTo, range.upperBound)
    }

    // MARK: - Private key blocks

    /// `-----BEGIN … PRIVATE KEY-----` to its end, or as far as it looks
    /// like a key when the end is missing.
    private mutating func keyBlock(_ at: Int) -> Int? {
        var i = at
        while i < b.count, b[i] == 45 { i += 1 }
        guard i - at >= 4 else { return nil }
        if i < b.count, b[i] == 32 { i += 1 }
        guard matches(i, "BEGIN ") else { return nil }
        let limit = min(b.count, i + 80)
        var head = i + 6
        while head < limit, b[head] != 45, !Self.isNewline(b[head]) { head += 1 }
        guard head < limit, b[head] == 45, contains(i..<head, "PRIVATE KEY") || contains(i..<head, "Static key") else { return nil }
        while head < b.count, b[head] == 45 { head += 1 }

        let bytes = b
        // The next "-----END" or "-----BEGIN", whichever comes first.
        let end = keyEnds.next(from: head, in: b) { i in
            bytes[i] == 45 && i + 9 < bytes.count && bytes[i + 1] == 45 && bytes[i + 2] == 45
                && (Self.matches(bytes, i + 3, "-END ") || Self.matches(bytes, i + 3, "- END ") || Self.matches(bytes, i + 3, " END ")
                    || Self.matches(bytes, i + 3, "-BEGIN") || Self.matches(bytes, i + 3, "- BEGIN") || Self.matches(bytes, i + 3, " BEGIN"))
        }
        if end < b.count, contains(end..<min(b.count, end + 9), "END") {
            var tail = end
            while tail < b.count, b[tail] == 45 { tail += 1 }
            let stop = min(b.count, tail + 80)
            while tail < stop, b[tail] != 45, !Self.isNewline(b[tail]) { tail += 1 }
            while tail < b.count, b[tail] == 45 { tail += 1 }
            add(at..<tail)
            return tail
        }
        let tail = keyLines(from: head)
        guard tail > head else { return nil }
        add(at..<tail)
        return tail
    }

    private static let keyHeaders: [StaticString] = ["Proc-Type:", "DEK-Info:", "Version:", "Comment:", "Charset:", "Hash:"]

    /// Lines of nothing but key, in a quote or not. Returns the end of the
    /// last one.
    private mutating func keyLines(from start: Int) -> Int {
        var at = start, last = start, isFirst = true
        while at < b.count {
            let end = lineEnd(at)
            var from = at
            while from < end, Self.isBlank(b[from]) || (!isFirst && Self.isAny(b[from], 62, 124, 42, 34, 39)) { from += 1 }
            var to = end
            while to > from, Self.isBlank(b[to - 1]) || Self.isAny(b[to - 1], 34, 39, 44, 92) { to -= 1 }
            if to > from {
                let line = from..<to
                let isKey = line.allSatisfy { Self.isBase64(b[$0]) || b[$0] == 92 || b[$0] == 45 || b[$0] == 95 }
                let isHeader = Self.keyHeaders.contains { matches(from, $0) }
                guard isKey || isHeader else { break }
                // After a blank line only a long one still belongs to it.
                if last < at - 1, !isFirst, line.count < 30, last > start { break }
                last = to
            }
            isFirst = false
            at = end + 1
        }
        return last
    }

    // MARK: - Tokens

    private mutating func token(_ at: Int, isStart: Bool) -> Int? {
        guard at + 1 < b.count else { return nil }
        if SecretShapes.beginsToken(b[at], b[at + 1]) {
            if let end = knownToken(at, isStart: isStart) { return end }
        }
        if isStart, b[at] == 101, matches(at, "eyJ"), at == 0 || !Self.isBase64URL(b[at - 1]) { return jsonToken(at) }
        return nil
    }

    private mutating func knownToken(_ at: Int, isStart: Bool) -> Int? {
        for token in SecretShapes.tokensByFirst[Int(b[at])] where isStart || token.anywhere {
            guard at + token.prefix.count < b.count, b[at + 1] == token.prefix[1], isAt(at, token.prefix) else { continue }
            let from = at + token.prefix.count
            let end = tokenEnd(from, token)
            guard let end else { continue }
            add(at..<end)
            if token.prefix.first == 65, case .capitals = token.body { pair(after: end) }
            return end
        }
        return nil
    }

    private func isAt(_ at: Int, _ word: [UInt8]) -> Bool {
        var i = 0
        while i < word.count { if b[at + i] != word[i] { return false }; i += 1 }
        return true
    }

    private mutating func tokenEnd(_ from: Int, _ token: SecretShapes.Token) -> Int? {
        func belongs(_ byte: UInt8) -> Bool {
            switch token.body {
            case .capitals: (65...90).contains(byte) || (48...57).contains(byte)
            case .word(let also): Self.isAlnum(byte) && byte < 128 || also.utf8.contains(byte)
            }
        }
        // First a short look, so that a long run of prefixes stays cheap.
        var end = from, letters = 0, digits = 0, capitals = 0, last: UInt8 = 0, differ = 0
        let window = min(b.count, from + 128)
        while end < window, belongs(b[end]) {
            if (48...57).contains(b[end]) { digits += 1 } else if (65...90).contains(b[end]) { capitals += 1 } else { letters += 1 }
            if b[end] != last { differ += 1 }
            last = b[end]
            end += 1
        }
        let atLineEnd = end == b.count || Self.isNewline(b[end]) || (b[end] == 92 && end + 1 < b.count && Self.isNewline(b[end + 1]))
        // A whole token on two lines may begin with only a few letters.
        let isCut = atLineEnd && end < b.count && token.full != nil
        if end - from < token.least {
            guard isCut, end - from >= 4, let longer = joined(end, have: end - from, full: token.full) else { return nil }
            return longer
        }
        guard differ >= 4 else { return nil }
        if token.mustMix {
            guard digits > 0, letters + capitals > 0, token.body.isPlain || digits + capitals >= 3 else { return nil }
        }
        while end < b.count, belongs(b[end]) { end += 1 }
        // A full stop or dash after it is the sentence's.
        while end > from, Self.isAny(b[end - 1], 45, 46, 95, 47), end - from > token.least { end -= 1 }
        if case .capitals = token.body {
            guard end - from <= 20, end == b.count || !Self.isAlnum(b[end]) else { return nil }
        }
        if end == b.count || !Self.isNewline(b[end]) && b[end] != 92 { return end }
        return joined(end, have: end - from, full: token.full) ?? end
    }

    /// `eyJ….eyJ….…`, three parts, or five when encrypted.
    private mutating func jsonToken(_ at: Int) -> Int? {
        var end = at, dots = 0, first = 0, isLast = false
        while true {
            while end < b.count {
                // An unsigned one ends in a dot.
                if b[end] == 46, dots < 4, dots == 1 || b[end - 1] == 46 || end + 1 < b.count && (Self.isBase64URL(b[end + 1]) || Self.isNewline(b[end + 1])) {
                    if dots == 0 { first = end - at }
                    dots += 1
                } else if !Self.isBase64URL(b[end]) { break }
                end += 1
            }
            guard end - at >= 20, end < b.count, let next = nextLineText(end), Self.isNewline(b[end]) || b[end] == 92, !isLast, dots == 0 || !matches(next, "eyJ"), isKeyish(next, after: end - at) else { break }
            isLast = !isKeyish(next, after: 0)
            end = next
        }
        guard dots > 0, first >= 10, end - at >= 20 else { return nil }
        add(at..<end)
        return end
    }

    /// The secret half of an AWS key has no shape of its own, but stands
    /// close to the first half.
    private mutating func pair(after start: Int) {
        let limit = min(b.count, start + 240)
        var at = start
        while at < limit {
            guard Self.isBase64(b[at]) else { at += 1; continue }
            var end = at, upper = 0, lower = 0, digits = 0
            while end < b.count, end - at <= 41, Self.isBase64(b[end]) {
                switch b[end] {
                case 65...90: upper += 1
                case 97...122: lower += 1
                case 48...57: digits += 1
                default: break
                }
                end += 1
            }
            if end - at == 40, upper >= 3, lower >= 3, digits >= 1 { add(at..<end); return }
            at = end
        }
    }

    /// `123456789:AA…`, a Telegram bot.
    private mutating func telegram(_ at: Int) -> Int? {
        var colon = at
        while colon < b.count, colon - at <= 10, (48...57).contains(b[colon]) { colon += 1 }
        guard (8...10).contains(colon - at), colon + 30 < b.count, b[colon] == 58, b[colon + 1] == 65, b[colon + 2] == 65 else { return nil }
        var end = colon + 1
        while end < b.count, end - colon < 60, Self.isBase64URL(b[end]) { end += 1 }
        guard end - colon >= 30 else { return nil }
        add(at..<end)
        return end
    }

    // MARK: - One that goes on in the next line

    /// Where the text of the next line begins, past a quote mark or indent.
    private func nextLineText(_ lineEnd: Int) -> Int? {
        var at = lineEnd
        if at < b.count, b[at] == 92 { at += 1 }
        if at < b.count, b[at] == 13 { at += 1 }
        if at < b.count, b[at] == 10 { at += 1 }
        let limit = min(b.count, at + 64)
        while at < limit, Self.isBlank(b[at]) || b[at] == 62 { at += 1 }
        return at < limit && !Self.isNewline(b[at]) ? at : nil
    }

    /// The run at `at` fills its line and is mixed like a key, or has a long
    /// key before it.
    private func isKeyish(_ at: Int, after have: Int) -> Bool {
        var end = at, digits = 0, capitals = 0, small = 0, signs = 0, marks = 0
        let limit = min(b.count, at + 256)
        while end < limit, !Self.isSpace(b[end]) {
            // `NAME="x"` is the next setting.
            if marks > 0 || end > at && b[end - 1] == 61, ![34, 39, 96, 44, 59, 92, 61].contains(b[end]) { return false }
            switch b[end] {
            case 48...57: digits += 1
            case 65...90: capitals += 1
            case 97...122: small += 1
            case 43, 47, 61, 46, 45, 95: signs += 1
            case 34, 39, 96, 44, 59, 92: marks += 1
            default: return false
            }
            end += 1
        }
        var rest = end
        while rest < limit, Self.isBlank(b[rest]) { rest += 1 }
        guard rest >= b.count || rest == limit || Self.isNewline(b[rest]) else { return false }
        if digits > 0 { return small + capitals > 0 || end - at >= 6 || have >= 20 }
        let isWord = capitals == 1 && small > 2 && signs == 0 && (65...90).contains(b[at])
            && (at..<end).contains { [97, 101, 105, 111, 117, 121].contains(b[$0]) }
        if have >= 20, marks == 0, !isWord, end < limit || end == b.count { return true }
        // "Next" is a word. "xKqRt" or "Zg==" is not.
        return (capitals > 1 && small > 0) || (signs > 0 && b[end - 1] == 61) || (capitals == 1 && small > 1 && !(65...90).contains(b[at]))
    }

    /// Follows a token over line ends. Nil if it doesn't go on.
    private mutating func joined(_ end: Int, have: Int, full: Int?) -> Int? {
        var end = end, have = have, moved = false
        while end < b.count, Self.isNewline(b[end]) || (b[end] == 92 && end + 1 < b.count && Self.isNewline(b[end + 1])) {
            guard let next = nextLineText(end) else { break }
            if let full {
                // The length is known, so take exactly what is missing.
                guard have < full else { break }
                var to = next
                while to < b.count, have + to - next < full, Self.isBase64URL(b[to]) { to += 1 }
                guard have + to - next == full, to == b.count || !Self.isAlnum(b[to]) else {
                    guard to > next, to == b.count || !Self.isAlnum(b[to]) else { break }
                    if to < b.count, !Self.isNewline(b[to]) { return hasLetterAndDigit(next..<to) ? to : moved ? end : nil }
                    guard isKeyish(next, after: have) else { break }
                    have += to - next
                    end = to
                    moved = true
                    continue
                }
                return to
            }
            guard have >= 20, isKeyish(next, after: have) else { break }
            // One plain word may be the end of a key. A second is a list.
            let isLast = !isKeyish(next, after: 0)
            var to = next
            while to < b.count, Self.isBase64URL(b[to]) || Self.isAny(b[to], 43, 47, 61, 46) { to += 1 }
            guard to > next else { break }
            have += to - next
            end = to
            moved = true
            if isLast { break }
        }
        return moved ? end : nil
    }

    // MARK: - Headers

    private mutating func bearerOrBasic(_ at: Int) {
        let isBearer = matchesAnyCase(at, "bearer")
        guard isBearer || matchesAnyCase(at, "basic") else { return }
        var from = at + (isBearer ? 6 : 5)
        guard from < b.count, Self.isBlank(b[from]) else { return }
        while from < b.count, Self.isBlank(b[from]) { from += 1 }
        let end = valueEnd(from, runEnd(from))
        guard end > from, !isPlaceholder(from..<end) else { return }
        if isBearer {
            guard end - from >= 12, isStrong(from..<end) else { return }
        } else {
            guard let plain = decodedBase64(from..<end), plain.contains(58) else { return }
        }
        add(from..<(joined(end, have: end - from, full: nil) ?? end))
    }

    private func decodedBase64(_ range: Range<Int>) -> [UInt8]? {
        guard range.count >= 4, range.count <= 1_024 else { return nil }
        var out: [UInt8] = [], bits = 0, held = 0
        for i in range {
            let value: Int
            switch b[i] {
            case 65...90: value = Int(b[i]) - 65
            case 97...122: value = Int(b[i]) - 71
            case 48...57: value = Int(b[i]) + 4
            case 43, 45: value = 62
            case 47, 95: value = 63
            case 61: continue
            default: return nil
            }
            held = (held << 6 | value) & 0xFFFF
            bits += 6
            if bits >= 8 { bits -= 8; out.append(UInt8(held >> bits & 0xFF)) }
        }
        return out.allSatisfy { $0 >= 32 && $0 != 127 } ? out : nil
    }

    // MARK: - Passwords in addresses

    /// `at` is just past `://`.
    private mutating func address(_ at: Int) {
        let run = runEnd(at)
        guard at < run else { return }
        let bytes = b
        let stop = min(run, slashes.next(from: at, in: b) { [47, 63, 35, 34, 39, 60, 62, 96].contains(bytes[$0]) })
        var sign = -1, look = at
        while true {
            let next = signs.next(from: look, in: b) { bytes[$0] == 64 }
            guard next < stop else { break }
            sign = next
            look = next + 1
        }
        var colon = at
        // A name before the password longer than this isn't one.
        let far = min(stop, at + 256)
        while colon < far, b[colon] != 58 { colon += 1 }
        let hasColon = colon < far
        if sign < 0 {
            // `/`, `?` or `#` inside the password itself.
            guard hasColon, b[at] != 91 else { return }
            var port = colon + 1
            while port < stop, port - colon <= 5, (48...57).contains(b[port]) { port += 1 }
            if port == stop, port > colon + 1 || stop == run { return }
            sign = signs.next(from: colon, in: b) { bytes[$0] == 64 }
            guard sign < run, sign - colon <= 256 else { return }
        }
        if hasColon, colon < sign {
            let secret = colon + 1..<sign
            guard !isPlaceholder(secret) else { return }
            add(secret)
        } else if sign - at >= 16, isStrong(at..<sign) {
            add(at..<sign) // a token in place of the name
        }
    }

    // MARK: - Labels

    private struct Label {
        let kind: SecretShapes.Kind
        /// Where the label's words end.
        let end: Int
        /// How many words stand before the one that names the secret.
        let lead: Int
        /// `--password`
        let isFlag: Bool
        /// `max_tokens`
        let counts: Bool
        let isPlural: Bool
        /// "password is"
        var isLinked = false
        /// "pin is near house"
        var isSentence = false

        var isLogin: Bool { kind == .login || kind == .account }
    }

    /// Reads the words that end at `end`, and says whether they name a secret.
    private mutating func label(before end: Int, from floor: Int = 0) -> Label? {
        guard hints.any(max(floor, end - 192)..<end) else { return nil }
        var end = end, skipped = 0
        while end > floor, skipped < 12, Self.mayFollowLabel(b[end - 1]) { end -= 1; skipped += 1 }
        if end > floor, b[end - 1] == 41 { // "Password (guest):"
            var open = end - 1
            let limit = max(floor, end - 48)
            while open > limit, b[open] != 40, !Self.isNewline(b[open]) { open -= 1 }
            guard b[open] == 40 else { return nil }
            end = open
            while end > floor, b[end - 1] != 93, Self.mayFollowLabel(b[end - 1]) { end -= 1 }
        }
        if end - 3 > floor, isNativeLink(before: end) {
            end -= 3
            if end - 6 > floor, matches(end - 6, "现在") || matches(end - 6, "現在") { end -= 6 } // "is now"
        }
        guard end > floor, Self.isAlnum(b[end - 1]), mayBeLabel(before: end, from: floor) else { return nil }
        if known.end != end || known.floor != floor { known = (end, floor, readLabel(before: end, from: floor)) }
        return known.label
    }

    private mutating func readLabel(before end: Int, from floor: Int) -> Label? {
        var start = end
        let limit = max(floor, end - 72)
        while start > limit, Self.isInLabel(b[start - 1]) || b[start - 1] == 39 && start - 1 > limit && b[start - 2] | 0x20 == 100 { start -= 1 } // d'ordine

        squashed.removeAll(keepingCapacity: true)
        self.starts.removeAll(keepingCapacity: true)
        var isStart = true, i = start - 1
        while i + 1 < end {
            i += 1
            var byte = b[i]
            guard Self.isAlnum(byte) else { isStart = true; continue }
            if byte >= 65, byte <= 90 {
                if isHump(i, from: start, to: end) { isStart = true }
                byte |= 0x20
            } else if i > start, b[i - 1] == 0xC3, byte >= 0x80, byte <= 0x9E { byte += 0x20 }
            squashed.append(byte)
            self.starts.append(isStart)
            isStart = false
        }
        var count = squashed.count
        while count > 0, (48...57).contains(squashed[count - 1]) { count -= 1 }
        guard count > 1 else { return nil }

        var hit = term(endingAt: count), isLinked = false, isSentence = false
        if hit == nil {
            var last = count - 1
            while last > 0, !self.starts[last] { last -= 1 }
            if last > 0, isWord(last..<count, in: SecretShapes.labelEndings) { hit = term(endingAt: last) }
        }
        if hit == nil { // "password for the router"
            var from = 0, i = 0
            while i < count {
                i += 1
                guard i == count || self.starts[i] else { continue }
                // "The password is:"
                if from > 0, isWord(from..<i, in: i == count ? SecretShapes.links : SecretShapes.connectors), let before = term(endingAt: from) {
                    (hit, isLinked) = (before, i == count)
                    isSentence = isWord(from..<i, in: SecretShapes.links)
                    break
                }
                from = i
            }
        }
        guard let hit else { return nil }
        var counts = false, from = 0, lead = 0, at = 0
        while at <= hit.start {
            if at == hit.start || self.starts[at] {
                if at > from, isWord(from..<at, in: SecretShapes.counting) { counts = true }
                if at < hit.start { lead += 1 }
                from = at
            }
            at += 1
        }
        return Label(
            kind: hit.term.kind, end: end, lead: lead, isFlag: isFlag(before: end),
            counts: counts, isPlural: hit.term.word.last == 115 || hit.term.word.last == 114, isLinked: isLinked, isSentence: isSentence)
    }

    /// A capital that begins a word: `apiKey`, `APIKey`.
    private func isHump(_ i: Int, from start: Int, to end: Int) -> Bool {
        guard i > start, b[i] >= 65, b[i] <= 90 else { return false }
        let last = b[i - 1]
        if last >= 97 && last <= 122 || last >= 48 && last <= 57 { return true }
        return i + 1 < end && last >= 65 && last <= 90 && b[i + 1] >= 97 && b[i + 1] <= 122
    }

    /// A quick no for nearly every place. A label's word ends right here, or
    /// stands before one of the few words that may follow it.
    private mutating func mayBeLabel(before end: Int, from floor: Int) -> Bool {
        var last = end
        while last > floor, end - last < 80, !Self.isAlnum(b[last - 1]) || b[last - 1] >= 48 && b[last - 1] <= 57 { last -= 1 }
        guard last > floor else { return false }
        if hints.any(last - 1..<last) { return true }
        // Not at the end of a word, so what follows is cut short.
        let isInside = end < b.count && Self.isAlnum(b[end])
        var at = max(floor, end - 73)
        while let hint = hints.first(from: at, to: end) {
            if isInside || carries(hint) { return true }
            at = hint + 1
        }
        return false
    }

    /// Is the word after `hint` one that may follow a label? Asked once.
    private mutating func carries(_ hint: Int) -> Bool {
        if let known = hints.carries(hint) { return known }
        var from = hint + 1
        while from < b.count, from - hint < 72, !Self.isAlnum(b[from]) { from += 1 }
        var to = from
        while to < b.count, to - from < 24, Self.isAlnum(b[to]), to == from || !isHump(to, from: from, to: b.count) { to += 1 }
        var plain = to
        while plain > from, b[plain - 1] >= 48, b[plain - 1] <= 57 { plain -= 1 }
        squashed.removeAll(keepingCapacity: true)
        for i in from..<to { squashed.append(b[i] >= 65 && b[i] <= 90 ? b[i] | 0x20 : b[i]) }
        let isOne = [0..<to - from, 0..<plain - from].contains { word in
            isWord(word, in: SecretShapes.connectors) || isWord(word, in: SecretShapes.labelEndings) || isWord(word, in: SecretShapes.links)
        }
        hints.remember(hint, carries: isOne)
        return isOne
    }

    private static func mayFollowLabel(_ byte: UInt8) -> Bool {
        switch byte {
        case 32, 9, 42, 95, 96, 34, 39, 93, 63, 92, 126, 33: true
        default: false
        }
    }

    private static func isInLabel(_ byte: UInt8) -> Bool {
        switch byte {
        case 32, 95, 45, 46, 47, 9: true
        default: isAlnum(byte)
        }
    }

    /// `--password`
    private func isFlag(before end: Int) -> Bool {
        var start = end
        while start > 0, end - start < 72, Self.isAlnum(b[start - 1]) || b[start - 1] == 45 || b[start - 1] == 95 { start -= 1 }
        return start + 2 < end && b[start] == 45 && b[start + 1] == 45 && b[start + 2] != 45
    }

    private func isWord(_ range: Range<Int>, in words: SecretShapes.Words) -> Bool {
        !range.isEmpty && words.mayHold(first: squashed[range.lowerBound], count: range.count)
            && words.all.contains(String(decoding: squashed[range], as: UTF8.self))
    }

    private func term(endingAt end: Int) -> (term: SecretShapes.Term, start: Int)? {
        guard end > 0 else { return nil }
        let terms = SecretShapes.termsByLast[Int(squashed[end - 1])]
        var next = 0
        while next < terms.count {
            let term = terms[next], start = end - term.word.count
            next += 1
            guard start >= 0, squashed[start] == term.word[0], !term.isWhole || starts[start] else { continue }
            var i = 1
            while i < term.word.count, squashed[start + i] == term.word[i] { i += 1 }
            if i >= term.word.count { return (term, start) }
        }
        return nil
    }

    /// The last word before a `:`, for `name:` and `value:`.
    private func lastWord(before end: Int) -> String? {
        var end = end
        let limit = max(0, end - 24)
        while end > limit, Self.isAny(b[end - 1], 32, 34, 39, 42, 92) { end -= 1 }
        var start = end
        while start > limit, (65...90).contains(b[start - 1] & 0xDF) { start -= 1 }
        guard start < end, end - start <= 8 else { return nil }
        return String(decoding: b[start..<end].map { $0 | 0x20 }, as: UTF8.self)
    }

    // MARK: - Labelled values

    /// `at` is a `:` or `=`.
    private mutating func labelled(_ at: Int) {
        guard at > 0 else { return }
        var from = at + 1
        while from < b.count, from <= at + 2, Self.isAny(b[from], 58, 61, 62, 126) { from += 1 }
        let hadBlank = from < b.count && Self.isBlank(b[from])
        while from < b.count, Self.isBlank(b[from]) { from += 1 }
        let isTight = b[at] == 61 && !hadBlank && !Self.isBlank(b[at - 1])

        if let label = label(before: at) ?? labelFurtherBack(at, hadBlank: hadBlank) {
            value(label, from: from, isTight: isTight || label.isFlag || label.kind == .loose && b[at] == 61)
            return
        }
        guard let word = lastWord(before: at) else { return pairAtHost(at) }
        if SecretShapes.nameLabels.contains(word) {
            var start = from
            while start < b.count, Self.isAny(b[start], 34, 39, 92) { start += 1 }
            var end = start
            while end < b.count, end - start < 64, Self.isAlnum(b[end]) || Self.isAny(b[end], 95, 45, 46) { end += 1 }
            if end > start, let label = label(before: end, from: start) { named = (label.kind, end) }
        } else if SecretShapes.valueLabels.contains(word), let named, at - named.end < 200 {
            value(Label(kind: named.kind, end: at, lead: 0, isFlag: false, counts: false, isPlural: false), from: from, isTight: true)
            self.named = nil
        } else { pairAtHost(at) }
    }

    /// `apiKey: String = "x"` and "Password for ada@example.com: x".
    private mutating func labelFurtherBack(_ at: Int, hadBlank: Bool) -> Label? {
        guard hadBlank else { return nil }
        var i = at - 1
        let limit = max(0, at - (b[at] == 61 ? 32 : 72))
        while i > limit, !Self.isNewline(b[i]) {
            if b[at] == 61 {
                if b[i] == 58 { return label(before: i) }
                guard Self.isAlnum(b[i]) || [32, 63, 60, 62, 91, 93, 46, 95].contains(b[i]) else { return nil }
            } else if b[i] == 32, b[i - 1] != 32, matchesAnyCase(i, " for ") || matches(i, " für ") || matchesAnyCase(i, " of ") {
                return label(before: i)
            }
            i -= 1
        }
        return nil
    }

    /// `bob:hunter22@db.example.com`, an address without its `https://`.
    private mutating func pairAtHost(_ at: Int) {
        guard Self.isAlnum(b[at - 1]), at + 1 < b.count, !Self.isSpace(b[at + 1]), b[at + 1] != 47 else { return }
        let end = min(runEnd(at + 1), at + 128)
        guard let sign = (at + 1..<end).last(where: { b[$0] == 64 }), sign + 2 < b.count, Self.isAlnum(b[sign + 1]),
              isStrong(at + 1..<sign), !isPlaceholder(at + 1..<sign) else { return }
        add(at + 1..<sign)
    }

    /// `<password>x</password>` and `<string name="api_key">x</string>`.
    private mutating func element(_ at: Int) {
        guard at + 1 < b.count, !Self.isSpace(b[at + 1]), b[at + 1] != 60 else { return }
        var open = at
        let limit = max(0, at - 64)
        while open > limit, b[open] != 60 { open -= 1 }
        var kind: SecretShapes.Kind?
        if b[open] == 60, open + 1 < at, b[open + 1] != 47 {
            var name = open + 1
            while name < at, !Self.isSpace(b[name]) { name += 1 }
            kind = label(before: name, from: open + 1)?.kind
        }
        if kind == nil, let named, at - named.end <= 3 { kind = named.kind }
        guard let kind else { return }
        let bytes = b
        let close = min(tags.next(from: at + 1, in: b) { bytes[$0] == 60 }, lineEnd(at + 1))
        let content = trimmed(at + 1..<close, from: at + 1)
        let label = Label(kind: kind, end: at, lead: 0, isFlag: false, counts: false, isPlural: false)
        if wholeIsSecret(content, label) { add(content) }
    }

    /// `define("DB_PASSWORD", "x")` and `setPassword("x")`.
    private mutating func argument(_ at: Int) {
        var from = at + 1
        while from < b.count, from < at + 4, b[from] == 32 { from += 1 }
        guard at > 3, from + 2 < b.count, Self.isAny(b[from], 34, 39) else { return }
        if b[at] == 40 {
            guard Self.isAlnum(b[at - 1]), let label = label(before: at), let close = closing(b[from], from: from + 1, to: min(b.count, from + 256), isEscaped: false),
                  isStrong(from + 1..<close), !(from + 1..<close).contains(where: { Self.isSpace(b[$0]) }) else { return }
            return value(label, from: from, isTight: true)
        }
        guard Self.isAny(b[at - 1], 34, 39) else { return }
        var open = at - 2
        while open > 0, at - open < 64, b[open] != b[at - 1] { open -= 1 }
        guard open > 0, b[open] == b[at - 1], b[open - 1] == 40, let label = label(before: at - 1, from: open + 1) else { return }
        value(label, from: from, isTight: true)
    }

    /// `curl -u name:x`, `redis-cli -a x` and `sshpass -p x`. `--password x` is in `spaced`.
    private mutating func flag(_ at: Int) {
        guard at + 1 < b.count else { return }
        if b[at + 1] == 45 {
            for name in Self.userFlags where matches(at, name) {
                let from = at + name.utf8CodeUnitCount
                if from < b.count, b[from] == 61 || Self.isBlank(b[from]) { return userAndPassword(from + 1, command: max(0, at - 200)..<at) }
            }
            return
        }
        if at + 4 < b.count, b[at + 1] == 97, Self.isBlank(b[at + 2]), contains(max(0, at - 200)..<at, "http") {
            userAndPassword(at + 3, command: max(0, at - 200)..<at)
            if at < coveredTo { return }
        }
        if at + 4 < b.count, b[at + 1] == 112 || b[at + 1] == 97 && contains(max(0, at - 200)..<at, "redis-cli"), !Self.isSpace(b[at + 2]) || b[at + 2] == 32 {
            let command = max(0, at - 200)..<at
            guard contains(command, "mysql") || contains(command, "sshpass") || contains(command, "mongo") || b[at + 1] == 97 || contains(command, " login") else { return }
            var from = at + 2
            while from < b.count, Self.isAny(b[from], 32, 34, 39) { from += 1 }
            let end = valueEnd(from, runEnd(from))
            if end > from, !isPlaceholder(from..<end), !isPath(from..<end), isStrong(from..<end) { add(from..<end) }
            return
        }
        if at + 4 < b.count, b[at + 1] == 117 { userAndPassword(at + 2, command: max(0, at - 200)..<at) }
    }

    private static let userFlags: [StaticString] = ["--user", "--auth", "--proxy-user", "--proxy-auth"]
    private static let webCommands: [StaticString] = ["curl ", "http ", "https ", "xh ", "xhs "]

    /// `name:x`, for a command that takes a name and a password in one.
    private mutating func userAndPassword(_ start: Int, command: Range<Int>) {
        guard Self.webCommands.contains(where: { contains(command, $0) }) else { return }
        var from = start
        while from < b.count, b[from] == 32 || b[from] == 34 || b[from] == 39 { from += 1 }
        let end = valueEnd(from, runEnd(from))
        let run = runEnd(from)
        if run > from + 1, b[run - 1] == 58, run + 1 < b.count, b[run] == 32 { // "-a admin: x"
            let end = valueEnd(run + 1, runEnd(run + 1))
            if isStrong(run + 1..<max(end, run + 1)), !isPlaceholder(run + 1..<end) { add(run + 1..<end) }
            return
        }
        guard from < end, let colon = (from..<min(end, from + 128)).first(where: { b[$0] == 58 }), colon + 1 < end,
              !isPlaceholder(colon + 1..<end) else { return }
        add(colon + 1..<end)
    }

    /// `password hunter22`, with only blanks between: spaces, tabs, or both.
    /// `at` is the first blank of the run, so a long run is read once.
    private mutating func spaced(_ at: Int) {
        var from = at
        while from < b.count, Self.isBlank(b[from]) { from += 1 }
        guard at > 2, from < b.count, !Self.isSpace(b[from]) else { return }
        if b[from] == 100, from + 1 < b.count, b[from + 1] == 39 { return } // Parola d'ordine
        // Other scripts are for `native`.
        guard b[at - 1] < 128, Self.isAlnum(b[at - 1]), mayHoldSecret(from: from, to: runEnd(from)) || isFlag(before: at), let label = label(before: at), !label.isLinked else { return }
        if label.isFlag { return value(label, from: from, isTight: true) }
        let end = valueEnd(from, runEnd(from))
        guard end > from, !isPlaceholder(from..<end), !(from..<min(end, from + 4)).contains(where: { isMark($0) }) else { return }
        let isQuoted = Self.isAny(b[from], 34, 39, 96)
        switch label.kind {
        case .password, .phrase, .key:
            if isQuoted { value(label, from: from, isTight: false) } else if end - from > 5, isStrong(from..<end), hasLetterAndDigit(from..<end) || label.kind != .key {
                guard !isPath(from..<end), !isCode(from..<end) else { return }
                add(from..<end)
            }
        case .pin:
            if Self.isAny(b[at - 1], 67, 86), digits(from..<end), end - from == 3 { return add(from..<end) } // CVC 731
            // "pin 4821" may be a chip's, "PIN 4821" and "door code 4821" aren't.
            guard Self.isAny(b[at - 1], 78, 101, 69), !label.isSentence, isCode(ofPin: from..<end) else { return }
            add(from..<end)
        default: break
        }
    }

    /// Plain words are no secret after a space or an "is", so most sentences
    /// about passwords are never read for a label.
    private func mayHoldSecret(from start: Int, to end: Int) -> Bool {
        let limit = min(end, start + 256)
        var at = start, rises = 0
        while at < limit {
            let byte = b[at]
            if !Self.isAlnum(byte), byte != 32, byte != 46, byte != 44 { return true }
            if byte >= 48, byte <= 57 { return true }
            if at > start, byte >= 65, byte <= 90, b[at - 1] >= 97 { rises += 1; if rises == 3 { return true } }
            at += 1
        }
        return limit < end
    }

    private static let links: [StaticString] = [
        "is ", "ist ", "was ", "war ", "lautet ", "est ", "es ", "to ", "auf ", "are ", "were ", "sind ", "waren ", "wäre ", "era ", "fue ",
        "será ", "sarà ", "sera ", "é ", "è ", "était ", "c'est ", "são ", "son ", "sono ", "sont ",
    ]
    private static let fillers: [StaticString] = [
        "now ", "set to ", "still ", "currently ", "just ", "jetzt ", "actually ", "dann ", "agora ", "ahora ", "maintenant ", "adesso ", "ora ",
    ]

    /// The password *is* hunter22. `at` begins the word between. The blank
    /// after the word may be a space or a tab, or blanks mixed.
    private mutating func linked(_ at: Int) {
        for word in Self.links where (word.utf8Start[0] == b[at] || word.utf8Start[0] == b[at] | 0x20) && matchesLink(at, word) {
            var from = at + word.utf8CodeUnitCount - 1
            while from < b.count, from < at + 16, Self.isBlank(b[from]) { from += 1 }
            for filler in Self.fillers where matchesAnyCase(from, filler) {
                from += filler.utf8CodeUnitCount
            }
            var end = at
            while end > 0, Self.isBlank(b[end - 1]) || b[end - 1] == 44 { end -= 1 } // "…, c'est x"
            return stated(end, valueAt: from)
        }
    }

    /// 是 为 為 は が 는 은 가 이
    private func isNativeLink(before end: Int) -> Bool {
        guard end >= 3, b[end - 1] >= 128, b[end - 3] >= 0xE3 else { return false }
        switch (b[end - 3], b[end - 2], b[end - 1]) {
        case (0xE6, 0x98, 0xAF), (0xE4, 0xB8, 0xBA), (0xE7, 0x82, 0xBA), (0xE3, 0x81, 0xAF), (0xE3, 0x81, 0x8C),
             (0xEB, 0x8A, 0x94), (0xEC, 0x9D, 0x80), (0xEA, 0xB0, 0x80), (0xEC, 0x9D, 0xB4): return true
        default: return false
        }
    }

    /// 密码是x, パスワードはxです, 비밀번호는 x입니다. `at` begins the value.
    private mutating func native(_ at: Int) {
        var end = at
        while end > 0, at - end < 3, b[end - 1] == 32 { end -= 1 }
        guard end < at || isNativeLink(before: end) else { return }
        stated(end, valueAt: at, until: nativeEnd(at))
    }

    /// The sentence goes on without a space, and such a letter ends the value.
    private mutating func nativeEnd(_ at: Int) -> Int {
        var stop = at
        let limit = min(b.count, at + 256)
        while stop < limit, !Self.isSpace(b[stop]), b[stop] < 0xE3 || b[stop] > 0xED { stop += 1 }
        return stop == at + 256 ? runEnd(at) : stop
    }

    /// 7392, 739-2 or A7K2-9QX4, but not the pins 10-12 or GPIO17.
    private func isCode(ofPin range: Range<Int>) -> Bool {
        guard range.count >= 4, range.count <= 40 else { return false }
        var digits = 0, letters = 0, run = 0, longest = 0, dash = -1, isMixed = false
        for i in range {
            if b[i] >= 48, b[i] <= 57 { digits += 1; run = 0 } else if b[i] == 45 { dash = dash < 0 ? i : dash; run = 0 } else if b[i] < 128, Self.isAlnum(b[i]) {
                letters += 1
                run += 1
                longest = max(longest, run)
                if digits > 0 { isMixed = true }
            } else { return false }
        }
        if letters > 0 { return isMixed && longest <= 3 && isStrong(range) }
        guard (4...8).contains(digits), b[range.upperBound - 1] != 45 else { return false }
        // Of 10-12 the second is the higher.
        let first = range.lowerBound..<max(dash, range.lowerBound), second = dash + 1..<range.upperBound
        return dash < 0 || first.count != second.count || !lowered(first).lexicographicallyPrecedes(lowered(second))
    }

    /// A value in a sentence, so it must look like a secret or be quoted.
    private mutating func stated(_ at: Int, valueAt from: Int, until stop: Int? = nil) {
        guard from < b.count, !Self.isSpace(b[from]), mayHoldSecret(from: from, to: lineEnd(from)), let label = label(before: at) else { return }
        if label.isLogin { // "are ada and x"
            _ = one(label, from: from, lineEnd: lineEnd(from), isTight: false, isNative: stop != nil)
            return
        }
        guard [.password, .phrase, .key, .token, .pin].contains(label.kind) else { return }
        if Self.isAny(b[from], 34, 39, 96) || from + 1 < b.count && b[from] == 42 && b[from + 1] == 42 { return value(label, from: from, isTight: false) }
        let end = valueEnd(from, stop ?? runEnd(from))
        guard end > from, !isPlaceholder(from..<end), !isPath(from..<end), !isCode(from..<end) else { return }
        if label.kind == .pin {
            // 2024年 is a year.
            guard isCode(ofPin: from..<end), !matches(end, "年"), !matches(end, "년") else { return }
        } else if label.kind == .password, digits(from..<end) {
            guard end - from >= 5, end >= b.count || !Self.isBlank(b[end]) || standsAlone(end, lineEnd(end)) else { return }
        } else { guard isStrong(from..<end) else { return } }
        add(from..<end)
    }

    private static let joins: [StaticString] = ["and ", "or ", "und ", "oder ", "et ", "e ", "y "]

    /// Judges what stands after a label and covers it.
    private mutating func value(_ label: Label, from start: Int, isTight: Bool) {
        var from = start
        // "**Password:** x"
        if from < b.count, b[from] == 42 || b[from] == 95 {
            var stars = from
            while stars < b.count, b[stars] == b[from], stars - from < 3 { stars += 1 }
            if stars >= b.count || Self.isSpace(b[stars]) {
                from = stars
                while from < b.count, Self.isBlank(b[from]) { from += 1 }
            }
        }
        let end = lineEnd(from)
        if from >= end || isBlockSign(from..<end) { return below(label, end, isBlock: from < end) }
        if b[from] == 91, !isMark(from), label.isPlural || (from + 1 < end && Self.isAny(b[from + 1], 34, 39)) { from += 1 }

        var rounds = 0
        // `password=&user=ada`
        if from + 1 < end, Self.isAny(b[from], 38, 59, 44), startsSetting(from + 1, end) { return }
        while from < end, let next = one(label, from: from, lineEnd: end, isTight: isTight) {
            // "Passwords: a, b and c"
            guard label.isPlural || Self.isAny(next < b.count ? b[next] : 0, 44, 47) && start != from, rounds < 64 else { break }
            rounds += 1
            from = next
            while from < end, [32, 9, 44, 47, 59, 34, 39, 96].contains(b[from]), from < next + 6 { from += 1 }
            for word in Self.joins where matches(from, word) { from += word.utf8CodeUnitCount }
            if from == next { break }
            if from < end, Self.isAny(b[from - 1], 34, 39, 96) { from -= 1 }
        }
    }

    /// One value on the label's own line. Returns where it ended, or nil if
    /// nothing was covered.
    private mutating func one(_ label: Label, from start: Int, lineEnd end: Int, isTight: Bool, isNative: Bool = false) -> Int? {
        var from = start
        guard !isMark(from) else { return nil }
        // Python's `b"x"` and C#'s `@"x"`
        if from + 1 < end, Self.isAny(b[from], 98, 114, 117, 102, 64), Self.isAny(b[from + 1], 34, 39) { from += 1 }
        // `"x"`, `'x'`, `` `x` `` and `\"x\"` inside other quotes.
        let isEscaped = b[from] == 92 && from + 1 < end && Self.isAny(b[from + 1], 34, 39)
        let quote = isEscaped ? b[from + 1] : b[from]
        if Self.isAny(quote, 34, 39, 96) {
            var open = from + (isEscaped ? 2 : 1)
            while open < end, b[open] == quote, open - from < 3 { open += 1 }
            if let close = closing(quote, from: open, to: min(end, open + 16_384), isEscaped: isEscaped) {
                let content = trimmed(open..<close, from: open)
                if label.kind == .authorization { return content.isEmpty ? nil : header(label, content.lowerBound, content.upperBound) }
                guard !content.isEmpty, wholeIsSecret(content, label) else { return nil }
                add(content)
                return min(end, close + (isEscaped ? 2 : 1))
            }
            // Never closed, so the quote is part of it.
            from = open
        }
        // "**x**"
        var stars = 0
        while from < end, b[from] == 42, stars < 2 { from += 1; stars += 1 }
        guard from < end, !Self.isSpace(b[from]), !isMark(from) else { return nil }

        if label.kind == .authorization { return header(label, from, end) }
        if label.kind == .cookie {
            guard let equals = (from..<min(end, from + 128)).first(where: { b[$0] == 61 }), isStrong(equals + 1..<min(end, runEnd(equals + 1))) else { return nil }
            var stop = from
            while stop < end, b[stop] != 34, b[stop] != 39 { stop += 1 }
            add(from..<stop)
            return stop
        }

        let run = min(end, runEnd(from))
        var stop = valueEnd(from, run)
        while stars > 0, stop > from, b[stop - 1] == 42 { stop -= 1; stars -= 1 }
        guard stop > from, !isPlaceholder(from..<stop), !isPath(from..<stop) else { return nil }
        if label.kind == .pin { return pin(from, stop, label.isPlural ? run : end) }
        if label.isLogin, run < end { // "ada / x"
            var second = run
            while second < end, Self.isAny(b[second], 32, 47, 58, 124) { second += 1 }
            var isPair = second > run + 1 || b[run - 1] == 44
            for word in Self.joins where matches(second, word) { second += word.utf8CodeUnitCount; isPair = true; break }
            let last = valueEnd(second, isNative ? nativeEnd(second) : min(end, runEnd(second)))
            guard isPair, last > second, isStrong(second..<last), !isPlaceholder(second..<last), !isPath(second..<last) else { return nil }
            add(second..<last)
            return last
        }
        // Quoted values are judged above. An unquoted name is code or prose.
        guard !isCode(from..<stop), !isName(from..<stop) else { return nil }

        let isAlone = isTight || standsAlone(stop, end)
        if label.kind == .phrase || label.kind == .password, !isTight, let phrase = phrase(from, end, isPhrase: label.kind == .phrase) {
            add(from..<phrase)
            return phrase
        }
        guard isSecret(from..<stop, label, isAlone: isAlone, isTight: isTight) else { return nil }
        stop = joined(stop, have: stop - from, full: nil) ?? stop
        add(from..<stop)
        return stop
    }

    /// The label had nothing after it, so the value may be on the next line.
    private mutating func below(_ label: Label, _ lineEnd0: Int, isBlock: Bool) {
        guard ![.cookie, .loose, .login, .account].contains(label.kind) else { return }
        var at = lineEnd0, blanks = 0, covered = false
        for _ in 0..<64 {
            guard at < b.count else { return }
            at += b[at] == 13 && at + 1 < b.count && b[at + 1] == 10 ? 2 : 1
            guard at < b.count else { return }
            let end = lineEnd(at)
            var from = at
            while from < end, Self.isBlank(b[from]) || b[from] == 62 { from += 1 }
            let isIndented = from > at && b[from - 1] != 62
            guard from < end else { // blank
                blanks += 1
                if blanks > 1 || covered { return }
                at = end
                continue
            }
            if matches(from, "```") || matches(from, "~~~") {
                if covered { return }
                at = end
                continue
            }
            var isItem = false
            if from + 1 < end, Self.isAny(b[from], 45, 42), b[from + 1] == 32 { from += 2; isItem = true }
            if covered, !isItem, !label.isPlural { return }
            let content = trimmed(from..<end, from: from)
            guard !content.isEmpty, !isMark(content.lowerBound) else { return }
            let isQuoted = Self.isAny(b[from], 34, 39, 96)
            if label.kind == .pin {
                guard pin(content.lowerBound, content.upperBound, content.upperBound) != nil else { return }
            } else if label.kind == .authorization {
                guard header(label, content.lowerBound, content.upperBound) != nil else { return }
            } else if let stop = phrase(content.lowerBound, content.upperBound, isPhrase: label.kind == .phrase) {
                add(content.lowerBound..<stop)
            } else {
                guard !content.contains(where: { Self.isSpace(b[$0]) }), b[content.upperBound - 1] != 58,
                      !isPlaceholder(content), !isPath(content), !isCode(content), !isStop(content) else { return }
                guard isStrong(content) || isQuoted || (isBlock || isIndented && !isItem) && !content.contains(where: { b[$0] == 58 })
                        || digits(content) && content.count >= 4 else { return }
                add(content.lowerBound..<(joined(content.upperBound, have: content.count, full: nil) ?? content.upperBound))
            }
            covered = true
            at = end
            if !isItem, !label.isPlural { return }
        }
    }

    /// `Authorization: Bearer x`
    private mutating func header(_ label: Label, _ from: Int, _ end: Int) -> Int? {
        let run = min(end, runEnd(from))
        let first = from..<valueEnd(from, run)
        var second = run
        while second < end, Self.isBlank(b[second]) { second += 1 }
        let isScheme = !first.isEmpty && first.count <= 20 && first.allSatisfy { Self.isAlnum(b[$0]) || b[$0] == 45 }
        if isScheme, second < end, first.upperBound == run {
            guard !isMark(second) else { return nil }
            let stop = valueEnd(second, min(end, runEnd(second)))
            let secret = second..<stop
            guard !secret.isEmpty, !isPlaceholder(secret), !isStop(secret), !isName(secret) || isStrong(secret) else { return nil }
            guard isStrong(secret) || standsAlone(stop, end) else { return nil }
            // `Digest username="…", response="…"` and `AWS4-HMAC-SHA256 …`
            var last = joined(stop, have: secret.count, full: nil) ?? stop
            if secret.contains(where: { b[$0] == 61 && $0 + 1 < stop && b[$0 + 1] != 61 }) { last = max(last, end) }
            add(second..<last)
            return last
        }
        guard !first.isEmpty, !isPlaceholder(first), !isStop(first), !isCode(first), !isName(first), isStrong(first) || first.count >= 8 && standsAlone(first.upperBound, end) else { return nil }
        add(first)
        return first.upperBound
    }

    /// Digits in groups, or a short code such as `A7-K9Q2`.
    private mutating func pin(_ from: Int, _ stop: Int, _ end: Int) -> Int? {
        var at = from, count = 0, last = from
        while at < end, count <= 12 {
            if (48...57).contains(b[at]) { count += 1; at += 1; last = at } else if
                Self.isAny(b[at], 32, 45), at + 1 < end, at > from, b[at - 1] != b[at], (48...57).contains(b[at + 1]) { at += 1 } else { break }
        }
        let isWholeWord = last >= end || !Self.isAlnum(b[last])
        // "PIN: 4821", but not "PIN: 4 digits" or "pin: 13" on a chip.
        if isWholeWord, count >= 4 || count == 3 && standsAlone(last, lineEnd(last)), count <= 12 {
            if !(count < 5 && startsWithUnit(last, lineEnd(last))) {
                while last < end, Self.isAny(b[last], 35, 42) { last += 1 }
                add(from..<last)
                return last
            }
            return nil
        }
        guard !isCode(from..<stop), !isStop(from..<stop), stop - from >= 4, isStrong(from..<stop) || (hasLetterAndDigit(from..<stop) && standsAlone(stop, end)) else { return nil }
        add(from..<stop)
        return stop
    }

    /// Four or more plain words, none of them the kind that make a sentence.
    private func phrase(_ from: Int, _ end: Int, isPhrase: Bool) -> Int? {
        var at = from, words = 0, functions = 0, last = from
        while at < end, words < 32 {
            var stop = at
            while stop < end, Self.isAlnum(b[stop]), b[stop] < 128 || isPhrase, stop - at < 20 { stop += 1 }
            guard stop > at, stop == end || Self.isBlank(b[stop]) else { return nil }
            let text = lowered(at..<stop)
            if SecretShapes.functionWords.contains(text) || SecretShapes.stops.contains(text) { functions += 1 }
            words += 1
            last = stop
            at = stop
            while at < end, Self.isBlank(b[at]) { at += 1 }
        }
        guard at >= end else { return nil }
        // The words of a wallet include "about" and "only".
        if isPhrase { return words >= 11 || (words >= 2 && functions == 0) ? last : nil }
        return words >= 4 && words <= 8 && functions == 0 ? last : nil
    }

    // MARK: - Judging a value

    /// The value is everything between two quotes, two tags or two bars.
    private mutating func wholeIsSecret(_ range: Range<Int>, _ label: Label) -> Bool {
        guard !range.isEmpty, !isMark(range.lowerBound), !isPlaceholder(range), !isPath(range) else { return false }
        if label.kind == .pin {
            let digits = range.count { (48...57).contains(b[$0]) }
            let others = range.count { !(48...57).contains(b[$0]) && b[$0] != 32 && b[$0] != 45 }
            return others == 0 ? (3...12).contains(digits) : range.count <= 32 && !range.contains { b[$0] == 32 } && isStrong(range)
        }
        if label.kind == .authorization {
            var word = range.lowerBound
            while word < range.upperBound, !Self.isBlank(b[word]) { word += 1 }
            while word < range.upperBound, Self.isBlank(b[word]) { word += 1 }
            guard word < range.upperBound else { return isStrong(range) }
            return !isMark(word) && !isPlaceholder(word..<range.upperBound) && isStrong(word..<range.upperBound)
        }
        if label.kind == .cookie { return isStrong(range) }
        guard range.contains(where: { Self.isBlank(b[$0]) }) else {
            return isSecret(range, label, isAlone: true, isTight: true)
        }
        // With spaces in it, one word of a sentence is enough to let it be.
        guard [.password, .phrase, .key, .token].contains(label.kind), range.count <= 256 else { return false }
        var at = range.lowerBound, hasStrong = false
        while at < range.upperBound {
            var stop = at
            while stop < range.upperBound, !Self.isBlank(b[stop]) { stop += 1 }
            let text = lowered(at..<stop)
            if SecretShapes.functionWords.contains(text.filter { $0.isLetter || $0 == "'" }) { return hasStrong && label.kind == .password ? isStrong(range.lowerBound..<firstBlank(range)) : false }
            if isStrong(at..<stop) { hasStrong = true }
            if at == range.lowerBound, SecretShapes.stops.contains(text) { return false }
            at = stop
            while at < range.upperBound, Self.isBlank(b[at]) { at += 1 }
        }
        return hasStrong || label.kind == .password || label.kind == .phrase
    }

    private func firstBlank(_ range: Range<Int>) -> Int { range.first { Self.isBlank(b[$0]) } ?? range.upperBound }

    private func isSecret(_ range: Range<Int>, _ label: Label, isAlone: Bool, isTight: Bool) -> Bool {
        guard !isStop(range) else { return false }
        let count = range.count
        if digits(range) {
            switch label.kind {
            case .password, .phrase: return count >= 5 || count == 4 && isAlone
            case .key, .token: return count >= 6 && isAlone && !label.counts
            default: return false
            }
        }
        // "8-16" and "12.5" are amounts.
        if range.allSatisfy({ (48...57).contains(b[$0]) || [45, 46, 44, 37, 43, 47].contains(b[$0]) }) {
            return label.kind == .password && isAlone && range.count { (48...57).contains(b[$0]) } >= 6
        }
        if label.isLogin {
            if label.kind == .login, isAlone, isStrong(range), !range.contains(where: { b[$0] == 58 || b[$0] == 47 }) { return true }
            guard isAlone, let middle = range.first(where: { Self.isAny(b[$0], 58, 47, 124) }), middle > range.lowerBound else { return false }
            return range.upperBound - middle > 3 && isStrong(middle + 1..<range.upperBound)
        }
        if isStrong(range) { return !(label.counts && !isAlone) }
        guard isAlone else { return false }
        switch label.kind {
        case .password, .phrase: return count >= 3
        case .key: return count >= 6
        case .token: return count >= 6 && (isTight || label.lead == 0)
        case .loose: return isTight && count >= 6
        default: return false
        }
    }

    /// Mixed the way people and machines make passwords.
    private func isStrong(_ whole: Range<Int>) -> Bool {
        let range = whole.lowerBound..<min(whole.upperBound, whole.lowerBound + 256)
        guard range.count >= 6 else { return false }
        var letters = 0, digits = 0, signs = 0, rises = 0, previous: UInt8 = 0
        for i in range {
            let byte = b[i]
            if (48...57).contains(byte) { digits += 1 } else if Self.isAlnum(byte) {
                letters += 1
                if (65...90).contains(byte), (97...122).contains(previous) { rises += 1 }
            } else if [33, 64, 35, 36, 37, 94, 38, 42, 43, 61, 63, 126].contains(byte), i + 1 < range.upperBound { signs += 1 }
            previous = byte
        }
        guard letters > 0 else { return signs > 0 && digits > 3 }
        if letters + digits < range.count, isPath(range) { return false }
        if digits > 0 { return !isNameWithDigits(range) }
        if signs > 0 { return !range.contains { b[$0] == 40 } }
        return rises >= 3 && range.count >= 10 && letters == range.count
    }

    /// "SHA-256", "12-digit", "v1.2.3", "ssh-ed25519".
    private func isNameWithDigits(_ range: Range<Int>) -> Bool {
        guard range.count <= 40 else { return false }
        if range.contains(where: { [33, 64, 35, 36, 37, 94, 38, 42, 43, 61, 63, 126].contains(b[$0]) }) { return false }
        let text = lowered(range)
        let plain = text.filter { $0.isLetter || $0.isNumber }
        if SecretShapes.namesWithDigits.contains(plain) || text.hasPrefix("ssh-") || text.hasPrefix("ecdsa-") { return true }
        // "SHA-256-hashed", "argon2id/bcrypt"
        let parts = text.split { !($0.isLetter || $0.isNumber) }.map(String.init)
        if parts.count > 1, parts.allSatisfy({ $0.allSatisfy(\.isLetter) || SecretShapes.namesWithDigits.contains($0) }) { return true }
        if parts.count > 1, SecretShapes.namesWithDigits.contains(parts[0] + parts[1]) { return true }
        // "12-digit", "90days"
        let number = text.prefix { $0.isNumber || "-.+,".contains($0) }
        if !number.isEmpty, SecretShapes.units.contains(String(text.dropFirst(number.count))) || number.count < text.count && parts.last.map(SecretShapes.units.contains) == true && number.count + parts[parts.count - 1].count >= text.count { return true }
        // 3つあります, 24時間
        if (1...3).contains(number.count), number.count < text.count, (0xE3...0xED).contains(b[range.lowerBound + number.utf8.count]), range.dropFirst(number.utf8.count).allSatisfy({ b[$0] >= 128 }) { return true }
        // Versions
        let version = text.first == "v" ? text.dropFirst() : text[...]
        if let first = version.first, first.isNumber, version.contains("."), version.split(separator: ".").prefix(2).allSatisfy({ $0.allSatisfy(\.isNumber) }) { return true }
        return false
    }

    private func isStop(_ range: Range<Int>) -> Bool {
        guard range.count <= 40 else { return false }
        let text = lowered(range)
        let plain = text.trimmingEnd(of: ".,;:!?)")
        if SecretShapes.stops.contains(plain) { return true }
        let parts = plain.split { "-_/".contains($0) }
        if parts.count > 1, parts.allSatisfy({ SecretShapes.stops.contains(String($0)) || SecretShapes.functionWords.contains(String($0)) || SecretShapes.labelEndings.all.contains(String($0)) }) { return true }
        return isNameWithDigits(range)
    }

    /// `newPassword`, `access_token`: a name for a secret and not the secret.
    private mutating func isName(_ range: Range<Int>) -> Bool {
        guard range.count <= 64, isNameLike(range, dots: true) else { return false }
        // `PasswordField` begins with it.
        if label(before: range.upperBound, from: range.lowerBound) != nil { return true }
        var at = range.lowerBound + 3
        while at < range.upperBound {
            if b[at] >= 65, b[at] <= 90, b[at - 1] >= 97, b[at - 1] <= 122, label(before: at, from: range.lowerBound) != nil { return true }
            at += 1
        }
        return false
    }

    /// Letters, `_` and `-` only.
    private func isNameLike(_ range: Range<Int>, dots: Bool) -> Bool {
        var at = range.lowerBound
        while at < range.upperBound {
            let byte = b[at]
            guard Self.isAlnum(byte) && !(byte >= 48 && byte <= 57) || byte == 95 || byte == 45 || dots && byte == 46 else { return false }
            at += 1
        }
        return true
    }

    /// `getToken()`, `config.password`, `os.environ["X"]`, `String?`
    private func isCode(_ whole: Range<Int>) -> Bool {
        let range = whole.lowerBound..<min(whole.upperBound, whole.lowerBound + 128)
        guard let first = range.first, Self.isAlnum(b[first]) || b[first] == 95 || b[first] == 64, !(48...57).contains(b[first]) else { return false }
        var at = first
        var isPlain = true
        var hasDot = false
        while at < range.upperBound, Self.isAlnum(b[at]) || b[at] == 95 || b[at] == 46 {
            if b[at] == 46 { hasDot = true } else if b[at] >= 48, b[at] <= 57 { isPlain = false }
            at += 1
        }
        if at < range.upperBound, Self.isAny(b[at], 40, 91), isPlain {
            let close: UInt8 = b[at] == 40 ? 41 : 93
            return at + 1 < range.upperBound && [34, 39, close].contains(b[at + 1]) || b[range.upperBound - 1] == close
        }
        // valueEnd may have dropped the closing bracket.
        if at == range.upperBound, whole.upperBound < b.count, b[whole.upperBound] == 40 { return true }
        let isOptional = at + 1 == range.upperBound && b[at] == 63
        guard isPlain, at == range.upperBound || isOptional else { return false }
        if isOptional, isStop(first..<at) || (65...90).contains(b[first]) { return true }
        guard hasDot else { return false }
        let parts = lowered(first..<at).split(separator: ".")
        return parts.count > 1 && parts.contains { SecretShapes.codeRoots.contains(String($0)) }
    }

    private func isPath(_ range: Range<Int>) -> Bool {
        guard let first = range.first else { return false }
        let limit = min(range.upperBound, first + 256)
        if b[first] == 126 || b[first] == 46, first + 1 < limit, b[first + 1] == 47 || matches(first, "../") { return true }
        if b[first] == 47 { return (first + 1..<limit).contains { b[$0] == 47 } && !(first..<limit).contains { Self.isAny(b[$0], 43, 61) } }
        if first + 2 < limit, b[first + 1] == 58, b[first + 2] == 92 { return true }
        var at = first
        while at < limit, at - first < 16, (97...122).contains(b[at]) || b[at] == 43 { at += 1 }
        return at > first && matches(at, "://")
    }

    private static let yamlTags: [StaticString] = ["vault", "ref", "sub", "secret", "env", "encrypted", "getatt", "reference"]

    /// `${PASSWORD}`, `<your token>`, `********`, `[REDACTED]`, `YOUR_API_KEY`
    private func isPlaceholder(_ whole: Range<Int>) -> Bool {
        guard let first = whole.first else { return true }
        if isMark(first) { return true }
        let range = whole.lowerBound..<min(whole.upperBound, whole.lowerBound + 128)
        let last = b[range.upperBound - 1]
        let second = range.count > 1 ? b[first + 1] : 0
        func isFiller(_ byte: UInt8) -> Bool {
            switch byte {
            case 42, 46, 45, 95, 63, 120, 88, 48, 35, 128...: true
            default: false
            }
        }
        func isWords(_ inner: Range<Int>) -> Bool { inner.allSatisfy { Self.isAlnum(b[$0]) || Self.isAny(b[$0], 32, 95, 45, 46, 58) } }
        switch b[first] {
        case 36: // $
            if second == 123 || second == 40 { return true }
            if range.count > 1, range.dropFirst().allSatisfy({ (65...90).contains(b[$0]) || b[$0] == 95 }) { return true }
            if range.count > 1, isCode(first + 1..<range.upperBound) { return true }
        case 123: if second == 123 { return true }
        case 33: // YAML's `!vault` and `!Ref`
            if Self.yamlTags.contains(where: { matchesAnyCase(first + 1, $0) }), range.dropFirst().allSatisfy({ Self.isAlnum(b[$0]) }) { return true }
        case 37: if last == 37, range.count > 2, isWords(first + 1..<range.upperBound - 1) { return true }
        case 60: if last == 62 || second == 37 || isWords(first + 1..<range.upperBound) { return true }
        case 91:
            // The closing bracket may have been taken for the sentence's.
            if isWords(first + 1..<range.upperBound - (last == 93 ? 1 : 0)) || second == 91 { return true }
        default: break
        }
        if range.count >= 2, isFiller(b[first]), isFiller(second), range.allSatisfy({ isFiller(b[$0]) }),
           Set(range.map { b[$0] }).count <= 3, !range.contains(where: { b[$0] >= 128 }) || range.count >= 3 && isDots(range) { return true }
        guard range.count <= 48, Self.isAny(b[first] | 0x20, 121, 109, 105, 101, 100), isNameLike(range, dots: false) else { return false }
        let text = lowered(range)
        return text.hasPrefix("your") || text.hasPrefix("my-") || text.hasPrefix("insert") || text.hasPrefix("enter") || text.hasPrefix("dein")
    }

    /// `••••••` and `…`
    private func isDots(_ range: Range<Int>) -> Bool {
        stride(from: range.lowerBound, to: range.upperBound - 2, by: 3).allSatisfy {
            b[$0] == 0xE2 && (b[$0 + 1] == 0x80 && [0xA2, 0xA6].contains(b[$0 + 2]) || b[$0 + 1] == 0x97 && b[$0 + 2] == 0x8F)
        }
    }

    private func isMark(_ at: Int) -> Bool { at < b.count && b[at] == 91 && matches(at, "[blacked") }

    private func digits(_ range: Range<Int>) -> Bool { range.allSatisfy { (48...57).contains(b[$0]) } }

    private func hasLetterAndDigit(_ range: Range<Int>) -> Bool {
        range.contains { (48...57).contains(b[$0]) } && range.contains { Self.isAlnum(b[$0]) && !(48...57).contains(b[$0]) }
    }

    /// Nothing follows, or something that begins a new thought.
    private func standsAlone(_ stop: Int, _ end: Int) -> Bool {
        var at = stop
        while at < end, Self.isBlank(b[at]) { at += 1 }
        guard at < end else { return true }
        if [40, 44, 59, 35, 124, 60, 41, 125, 93, 34, 39, 96, 45, 47, 92, 38, 42].contains(b[at]) { return true }
        // An en dash is made plain already. "user: bob password: x host: y"
        var word = at
        while word < end, word - at < 32, !Self.isSpace(b[word]) {
            if b[word] == 61 || b[word] == 58 { return true }
            word += 1
        }
        return false
    }

    private func startsWithUnit(_ at: Int, _ end: Int) -> Bool {
        var from = at
        while from < end, Self.isAny(b[from], 32, 45) { from += 1 }
        var stop = from
        while stop < end, stop - from < 16, Self.isAlnum(b[stop]) { stop += 1 }
        return stop > from && SecretShapes.units.contains(lowered(from..<stop))
    }

    /// `|` or `>`, with which YAML says that the text is on the next lines.
    private func isBlockSign(_ range: Range<Int>) -> Bool {
        guard let first = range.first, Self.isAny(b[first], 124, 62, 92) || Self.isSpace(b[first]) else { return false }
        let content = trimmed(range, from: range.lowerBound, quotes: false)
        return content.count <= 2 && !content.isEmpty && Self.isAny(b[content.lowerBound], 124, 62)
            && content.dropFirst().allSatisfy { Self.isAny(b[$0], 45, 43) }
            || content.count == 1 && b[content.lowerBound] == 92
    }

    // MARK: - Where a value ends

    /// Takes off what belongs to the text around it: a comma, a closing
    /// bracket, the next setting on the line. At most three bytes of a
    /// password that really ends in such signs are lost.
    private func valueEnd(_ from: Int, _ run: Int) -> Int {
        var end = run
        var at = from
        let window = min(run, from + 256)
        scan: while at < window {
            switch b[at] {
            case 34, 39, 96: // a quote that closes
                if at + 1 >= run || [44, 125, 93, 41, 58, 59, 62, 47, 92, 46].contains(b[at + 1]) { end = at; break scan }
            case 44, 59, 38: // , ; &
                if at > from, startsSetting(at + 1, run) || at + 1 < run && (0xE3...0xED).contains(b[at + 1]) { end = at; break scan } // x，用户名
            case 60: // <
                if at + 1 < run, b[at + 1] == 47 || Self.isAlnum(b[at + 1]), (at + 1..<min(run, at + 24)).contains(where: { b[$0] == 62 }) { end = at; break scan }
            case 124: // |
                if at > from { end = at; break scan }
            case 92: // \n \r \t in JSON or code, and \"
                if at + 1 < run, at > from, Self.isAny(b[at + 1], 110, 114, 116, 34),
                   at + 2 >= run || b[at + 1] == 34 || Self.isAny(b[at + 2], 92, 34) || startsSetting(at + 2, run) || matches(at + 2, "--") { end = at; break scan }
            default: break
            }
            at += 1
        }
        var taken = 0
        while end > from, taken < 3 {
            let last = b[end - 1]
            let open: UInt8 = last == 41 ? 40 : last == 93 ? 91 : last == 125 ? 123 : 0
            guard Self.isAny(last, 44, 59, 46, 58) || open != 0 && !(from..<min(end, from + 256)).contains(where: { b[$0] == open }) else { break }
            end -= 1
            taken += 1
        }
        return end
    }

    /// `user=` or `"user":`
    private func startsSetting(_ from: Int, _ run: Int) -> Bool {
        var at = from
        if at < run, Self.isAny(b[at], 34, 39) { return true }
        while at < run, at - from < 40, Self.isAlnum(b[at]) || Self.isAny(b[at], 95, 45, 46) { at += 1 }
        return at > from && at < run && (b[at] == 61 || b[at] == 58)
    }

    private func closing(_ quote: UInt8, from: Int, to end: Int, isEscaped: Bool) -> Int? {
        var at = from
        while at < end {
            if b[at] == 92 {
                if isEscaped, at + 1 < end, b[at + 1] == quote { return at }
                at += 2
                continue
            }
            // An apostrophe inside a word doesn't close.
            if b[at] == quote, quote != 39 || at + 1 >= end || !Self.isAlnum(b[at + 1]) { return at }
            at += 1
        }
        return nil
    }

    private func trimmed(_ range: Range<Int>, from: Int, quotes: Bool = true) -> Range<Int> {
        var low = max(range.lowerBound, from), high = max(range.upperBound, low)
        while low < high, Self.isSpace(b[low]) { low += 1 }
        while high > low, Self.isSpace(b[high - 1]) { high -= 1 }
        if quotes, high - low > 2, Self.isAny(b[low], 34, 39, 96), b[high - 1] == b[low] { low += 1; high -= 1 }
        while quotes, high - low > 4, b[low] == 42, b[high - 1] == 42 { low += 1; high -= 1 }
        return low..<high
    }

    // MARK: - Tables and forms

    /// What needs whole lines: a column named "Password", in Markdown or CSV,
    /// and a label alone on its line, as on a form or a screenshot.
    private mutating func lines() {
        var columns: [Int: Label] = [:], csv: (separator: UInt8, cells: Int, columns: [Int: Label])?
        var at = 0
        var previous: Range<Int>?
        var waiting: Label?, waited = 0
        while at < b.count {
            let end = lineEnd(at)
            defer { at = b[min(end, b.count - 1)] == 13 && end + 1 < b.count && b[end + 1] == 10 ? end + 2 : end + 1 }
            var from = at
            while from < end, Self.isBlank(b[from]) || b[from] == 62 { from += 1 }
            let line = from..<end
            guard !line.isEmpty else {
                (columns, csv, previous) = ([:], nil, nil)
                waited += 1
                if waited > 2 { waiting = nil }
                continue
            }
            if let label = waiting {
                waiting = nil
                let content = trimmed(line, from: from)
                if !content.isEmpty, !content.contains(where: { Self.isSpace(b[$0]) }) || label.kind == .pin, content.count <= 256, !isMark(content.lowerBound),
                   !isPlaceholder(content), !isPath(content), !isCode(content), b[content.upperBound - 1] != 58 {
                    if label.kind == .pin {
                        let count = content.count { (48...57).contains(b[$0]) }
                        if (4...8).contains(count), content.allSatisfy({ (48...57).contains(b[$0]) || Self.isAny(b[$0], 32, 45) }) { add(content) }
                    } else if isStrong(content) {
                        add(content.lowerBound..<(joined(content.upperBound, have: content.count, full: nil) ?? content.upperBound))
                    }
                }
            }
            let isRule = isRule(line)
            if isRule || line.prefix(512).contains(where: { b[$0] == 124 }) {
                if isRule {
                    columns = [:]
                    if let previous, line.contains(where: { b[$0] == 124 || b[$0] == 43 }) {
                        for (index, cell) in cells(previous, 124).enumerated() {
                            if let label = label(before: cell.upperBound, from: cell.lowerBound) { columns[index] = label }
                        }
                    }
                } else {
                    let row = cells(line, 124)
                    for (index, label) in columns where index < row.count { cover(row[index], label) }
                    // "| Password | x |", unless it heads a table itself.
                    if !headsTable(end) {
                        for (index, cell) in row.enumerated() where index + 1 < row.count && cell.count <= 48 {
                            if let label = label(before: cell.upperBound, from: cell.lowerBound), label.lead <= 3 { cover(row[index + 1], label) }
                        }
                    }
                }
                csv = nil
            } else {
                columns = [:]
                if let table = csv {
                    let row = cells(line, table.separator)
                    if row.count == table.cells {
                        for (index, label) in table.columns { cover(row[index], label) }
                    } else { csv = nil }
                }
                if csv == nil { csv = csvHeader(line, next: end + 1) }
            }
            waited = 0
            if line.count <= 48, csv == nil {
                var start = from
                while start < end, Self.isAny(b[start], 35, 32, 42) { start += 1 }
                var stop = end
                while stop > start, Self.isSpace(b[stop - 1]) || b[stop - 1] == 42 { stop -= 1 }
                if stop > start, Self.isAlnum(b[stop - 1]) || b[stop - 1] == 41, let label = label(before: stop, from: start),
                   label.lead <= 2, [.password, .key, .token, .pin].contains(label.kind), !(start..<stop).contains(where: { b[$0] == 58 || b[$0] == 61 || b[$0] == 46 }) {
                    waiting = label
                }
            }
            previous = line
        }
    }

    private mutating func cover(_ cell: Range<Int>, _ label: Label) {
        let content = trimmed(cell, from: cell.lowerBound)
        guard wholeIsSecret(content, label) else { return }
        // A table that explains tokens has one word in that column too.
        if [.key, .token, .loose].contains(label.kind), !isStrong(content), !content.contains(where: { (48...57).contains(b[$0]) }) { return }
        add(content)
    }

    /// `|---|:--:|` and `-----+-----`
    private func isRule(_ line: Range<Int>) -> Bool {
        var dashes = 0
        for i in line {
            switch b[i] {
            case 45: dashes += 1
            case 124, 58, 32, 9, 43, 13: break
            default: return false
            }
        }
        return dashes >= 2
    }

    private mutating func headsTable(_ end: Int) -> Bool {
        guard end + 1 < b.count else { return false }
        var from = end + 1
        while from < b.count, Self.isBlank(b[from]) || b[from] == 62 || b[from] == 10 && b[from - 1] == 13 { from += 1 }
        var to = from
        var hasBar = false
        while to < b.count, [45, 124, 58, 32, 9, 43].contains(b[to]) { hasBar = hasBar || b[to] == 124 || b[to] == 43; to += 1 }
        return hasBar && to > from + 1 && (to == b.count || Self.isNewline(b[to])) && isRule(from..<to)
    }

    /// Cells between unescaped, unquoted separators. A bar at either end of
    /// the line is the table's edge.
    private func cells(_ line: Range<Int>, _ separator: UInt8) -> [Range<Int>] {
        var cells: [Range<Int>] = [], start = line.lowerBound, inQuotes = false, at = start
        if separator == 124, at < line.upperBound, b[at] == 124 { at += 1; start = at }
        while at < line.upperBound {
            if b[at] == 92, separator == 124 { at += 2; continue }
            if b[at] == 34, separator != 124, inQuotes || trimmed(start..<at, from: start, quotes: false).isEmpty { inQuotes.toggle() }
            if b[at] == separator, !inQuotes { cells.append(start..<at); start = at + 1 }
            at += 1
        }
        if start < line.upperBound, separator != 124 || !trimmed(start..<line.upperBound, from: start).isEmpty { cells.append(start..<line.upperBound) } else if
            separator != 124 { cells.append(line.upperBound..<line.upperBound) }
        return cells
    }

    /// The first line of a CSV with a column that names a secret.
    private mutating func csvHeader(_ line: Range<Int>, next: Int) -> (separator: UInt8, cells: Int, columns: [Int: Label])? {
        guard hints.any(line) else { return nil }
        var separator: UInt8 = 0, length = 0, i = line.lowerBound - 1
        while i + 1 < line.upperBound {
            i += 1
            let byte = b[i]
            if byte == 44 || byte == 59 || byte == 9, separator == 0 || separator == byte { separator = byte; length = 0; continue }
            length += 1
            guard length <= 40 else { return nil }
            if Self.isAlnum(byte) { continue }
            switch byte {
            case 32, 95, 45, 34, 39, 13, 40, 41, 47: break
            default: return nil
            }
        }
        guard separator != 0 else { return nil }
        let row = cells(line, separator)
        guard row.count <= 256 else { return nil }
        var columns: [Int: Label] = [:]
        for (index, cell) in row.enumerated() where !cell.isEmpty {
            let content = trimmed(cell, from: cell.lowerBound)
            if !content.isEmpty, let label = label(before: content.upperBound, from: content.lowerBound), label.lead <= 3 { columns[index] = label }
        }
        guard !columns.isEmpty else { return nil }
        var from = next
        if from < b.count, b[from] == 10, b[from - 1] == 13 { from += 1 }
        while from < b.count, Self.isBlank(b[from]) && separator != b[from] || b[from] == 62 { from += 1 }
        guard from < b.count else { return nil }
        var end = from
        while end < b.count, end - from < 65_536, !Self.isNewline(b[end]) { end += 1 }
        guard cells(from..<end, separator).count == row.count else { return nil }
        return (separator, row.count, columns)
    }

    // MARK: - Bytes

    private mutating func lineEnd(_ at: Int) -> Int {
        let bytes = b
        return lineEnds.next(from: at, in: b) { Self.isNewline(bytes[$0]) }
    }

    private mutating func runEnd(_ at: Int) -> Int {
        let bytes = b
        return runEnds.next(from: at, in: b) { Self.isSpace(bytes[$0]) }
    }

    private func matches(_ at: Int, _ text: StaticString) -> Bool { Self.matches(b, at, text) }

    private static func matches(_ b: UnsafeBufferPointer<UInt8>, _ at: Int, _ text: StaticString) -> Bool {
        let count = text.utf8CodeUnitCount
        guard at >= 0, at + count <= b.count else { return false }
        for i in 0..<count where b[at + i] != text.utf8Start[i] { return false }
        return true
    }

    /// A link word (`"is "`) in any case, followed by a blank of either kind.
    private func matchesLink(_ at: Int, _ text: StaticString) -> Bool {
        let count = text.utf8CodeUnitCount
        guard at + count <= b.count, Self.isBlank(b[at + count - 1]) else { return false }
        for i in 0..<(count - 1) where b[at + i] != text.utf8Start[i] && b[at + i] | 0x20 != text.utf8Start[i] { return false }
        return true
    }

    /// `text` is lower case, with letters and spaces only.
    private func matchesAnyCase(_ at: Int, _ text: StaticString) -> Bool {
        let count = text.utf8CodeUnitCount
        guard at + count <= b.count else { return false }
        for i in 0..<count where b[at + i] != text.utf8Start[i] && b[at + i] | 0x20 != text.utf8Start[i] { return false }
        return true
    }

    private func contains(_ range: Range<Int>, _ text: StaticString) -> Bool {
        let last = range.upperBound - text.utf8CodeUnitCount, first = text.utf8Start[0]
        var at = range.lowerBound
        while at <= last {
            if b[at] == first, matches(at, text) { return true }
            at += 1
        }
        return false
    }

    private func lowered(_ range: Range<Int>) -> String {
        String(decoding: b[range].map { (65...90).contains($0) ? $0 | 0x20 : $0 }, as: UTF8.self)
    }

    /// ASCII letters and digits, and every letter outside ASCII.
    private static func isAlnum(_ byte: UInt8) -> Bool {
        // Asked for every byte, and ranges are slow in a debug build.
        byte >= 128 || byte >= 97 && byte <= 122 || byte >= 48 && byte <= 57 || byte >= 65 && byte <= 90
    }

    /// `[x, y].contains(byte)`, without the array that a debug build makes.
    private static func isAny(_ byte: UInt8, _ a: UInt8, _ b: UInt8) -> Bool { byte == a || byte == b }
    private static func isAny(_ byte: UInt8, _ a: UInt8, _ b: UInt8, _ c: UInt8) -> Bool { byte == a || byte == b || byte == c }
    private static func isAny(_ byte: UInt8, _ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> Bool { byte == a || byte == b || byte == c || byte == d }
    private static func isAny(_ byte: UInt8, _ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8, _ e: UInt8) -> Bool {
        byte == a || byte == b || byte == c || byte == d || byte == e
    }

    private static func isBase64(_ byte: UInt8) -> Bool { byte < 128 && isAlnum(byte) || byte == 43 || byte == 47 || byte == 61 }
    private static func isBase64URL(_ byte: UInt8) -> Bool { byte < 128 && isAlnum(byte) || byte == 45 || byte == 95 }
    private static func isBlank(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 }
    private static func isNewline(_ byte: UInt8) -> Bool { byte == 10 || byte == 13 }
    private static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (9...13).contains(byte) }
}

/// Remembers the answer to "where is the next one?", so that asking again a
/// little further on doesn't read the same bytes twice.
private struct Ahead {
    private var from = 0, at = -1

    mutating func next(from start: Int, in bytes: UnsafeBufferPointer<UInt8>, where isIt: (Int) -> Bool) -> Int {
        if start >= from, start <= at { return at }
        var i = start
        while i < bytes.count, !isIt(i) { i += 1 }
        (from, at) = (start, max(i, start))
        return at
    }
}

/// One bit for each byte of a text: may a word that names a secret end here?
/// Yes is a guess from three letters. No is certain.
private struct LabelHints {
    private var bits: [UInt64]
    /// What `SecretScanner.carries` found out: asked before, and yes.
    private var asked: [UInt64], yes: [UInt64]

    /// The last three bytes of every label, hashed. Two letters need no third.
    private static let tails: [UInt64] = {
        var table = [UInt64](repeating: 0, count: 1_024)
        func add(_ hash: Int) { table[hash >> 6] |= 1 << UInt64(hash & 63) }
        for term in SecretShapes.termsByLast.joined() {
            let word = term.word, last = word.count - 1
            if last > 1 { add(hash(word[last - 2], word[last - 1], word[last])) } else {
                for first in 0...255 { add(hash(UInt8(first), word[last - 1], word[last])) }
            }
        }
        return table
    }()

    private static func hash(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> Int {
        (Int(a) &* 961 &+ Int(b) &* 31 &+ Int(c) &* 257) & 0xFFFF
    }

    init(_ b: UnsafeBufferPointer<UInt8>) {
        var bits = [UInt64](repeating: 0, count: b.count >> 6 + 1)
        bits.withUnsafeMutableBufferPointer { bits in
            Self.tails.withUnsafeBufferPointer { tails in
                var first: UInt8 = 0, second: UInt8 = 0, raw: UInt8 = 0, at = 0
                while at < b.count {
                    var byte = b[at]
                    let isCapital = byte >= 65 && byte <= 90
                    // The same letters `label` reads, made small the same way.
                    if isCapital || byte >= 97 && byte <= 122 || byte >= 48 && byte <= 57 || byte >= 128 {
                        if isCapital { byte |= 0x20 } else if raw == 0xC3, byte >= 0x80, byte <= 0x9E { byte += 0x20 }
                        let hash = (Int(first) &* 961 &+ Int(second) &* 31 &+ Int(byte) &* 257) & 0xFFFF
                        if tails[hash >> 6] & (1 << UInt64(hash & 63)) != 0 { bits[at >> 6] |= 1 << UInt64(at & 63) }
                        first = second
                        second = byte
                    }
                    raw = b[at]
                    at += 1
                }
            }
        }
        self.bits = bits
        asked = [UInt64](repeating: 0, count: bits.count)
        yes = asked
    }

    func carries(_ at: Int) -> Bool? {
        let bit: UInt64 = 1 << UInt64(at & 63)
        return asked[at >> 6] & bit == 0 ? nil : yes[at >> 6] & bit != 0
    }

    mutating func remember(_ at: Int, carries: Bool) {
        asked[at >> 6] |= 1 << UInt64(at & 63)
        if carries { yes[at >> 6] |= 1 << UInt64(at & 63) }
    }

    /// The first place in the range where a label may end.
    func first(from: Int, to end: Int) -> Int? {
        guard from < end else { return nil }
        var i = from >> 6, word = bits[i] & ~UInt64(0) << UInt64(from & 63)
        while word == 0 {
            i += 1
            guard i << 6 < end else { return nil }
            word = bits[i]
        }
        let at = i << 6 + word.trailingZeroBitCount
        return at < end ? at : nil
    }

    func any(_ range: Range<Int>) -> Bool {
        guard !range.isEmpty else { return false }
        let first = range.lowerBound >> 6, last = (range.upperBound - 1) >> 6
        let low = ~UInt64(0) << UInt64(range.lowerBound & 63), high = ~UInt64(0) >> UInt64(63 - (range.upperBound - 1) & 63)
        if first == last { return bits[first] & low & high != 0 }
        if bits[first] & low != 0 || bits[last] & high != 0 { return true }
        var i = first + 1
        while i < last { if bits[i] != 0 { return true }; i += 1 }
        return false
    }
}

/// The text with look-alikes made plain, and where each byte came from.
private struct PlainBytes {
    var bytes: [UInt8] = []
    /// One more than there are bytes: the last is the end of the text.
    var origins: [Int32] = []

    /// Nil when the text is plain already, or too long to have offsets for.
    init?(_ source: UnsafeBufferPointer<UInt8>) {
        guard source.count < Int32.max, source.contains(where: { $0 >= 0xC2 }) else { return nil }
        bytes.reserveCapacity(source.count)
        origins.reserveCapacity(source.count + 1)
        var at = 0
        while at < source.count {
            let first = source[at]
            let length = first < 0x80 ? 1 : first < 0xE0 ? 2 : first < 0xF0 ? 3 : 4
            let end = min(source.count, at + length)
            switch Self.plain(source, at, length: end - at) {
            case .same:
                for i in at..<end { bytes.append(source[i]); origins.append(Int32(i)) }
            case .as(let byte): bytes.append(byte); origins.append(Int32(at))
            case .nothing: break
            }
            at = end
        }
        origins.append(Int32(source.count))
    }

    private enum Plain { case same, `as`(UInt8), nothing }

    @inline(__always)
    private static func plain(_ source: UnsafeBufferPointer<UInt8>, _ at: Int, length: Int) -> Plain {
        switch length {
        case 2:
            let scalar = UInt32(source[at] & 0x1F) << 6 | UInt32(source[at + 1] & 0x3F)
            switch scalar {
            case 0xA0: return .as(32)
            case 0x85: return .as(10)
            case 0xAD, 0x34F, 0x61C: return .nothing
            case 0xAB, 0xBB: return .as(34)
            default: return .same
            }
        case 3:
            let scalar = UInt32(source[at] & 0x0F) << 12 | UInt32(source[at + 1] & 0x3F) << 6 | UInt32(source[at + 2] & 0x3F)
            switch scalar {
            case 0x2000...0x200A, 0x202F, 0x205F, 0x3000: return .as(32)
            case 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2069, 0xFE00...0xFE0F, 0xFEFF: return .nothing
            case 0x2028, 0x2029: return .as(10)
            case 0x2010...0x2015, 0x2212: return .as(45)
            case 0x2192, 0x21D2: return .as(61) // "password → x"
            case 0x2018...0x201B, 0x2039, 0x203A: return .as(39)
            case 0x201C...0x201F, 0x300C...0x300F: return .as(34) // “ and 「
            case 0xFF01...0xFF5E: return .as(UInt8(scalar - 0xFEE0))
            default: return .same
            }
        case 4 where source[at] == 0xF3 && source[at + 1] == 0xA0: return .nothing
        default: return .same
        }
    }
}

private extension String {
    func trimmingEnd(of marks: String) -> String {
        var text = self[...]
        while let last = text.last, marks.contains(last) { text = text.dropLast() }
        return String(text)
    }
}

private extension SecretShapes.Body {
    /// Letters and digits only.
    var isPlain: Bool { if case .word(let also) = self { also.isEmpty } else { true } }
}
