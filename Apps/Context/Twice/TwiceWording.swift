import AppKit
import ContextDomain

/// What the offer says, in words.
enum TwiceWording {
    private static let words = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]

    static func number(_ count: Int) -> String { words.indices.contains(count) ? words[count] : count.formatted(.number.locale(Locale(identifier: "en_US"))) }

    static func question(_ offer: TwiceOffer) -> String {
        "You changed \(number(offer.done.count)). Do these \(number(offer.places.count)) the same way?"
    }

    static func button(_ offer: TwiceOffer) -> String { offer.places.count == 2 ? "Do both" : "Do all \(number(offer.places.count))" }

    /// What isn't seen at once: those left for the person, and those that are
    /// further up or down.
    static func rest(unsure: Int, outOfSight: Int) -> String {
        [unsure > 0 ? "\(number(unsure)) left for you" : nil, outOfSight > 0 ? "\(number(outOfSight)) out of sight" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    static func why(_ why: TwiceOffer.Why) -> String {
        switch why {
        case .inCode: "in code"
        case .inLink: "in a link"
        case .inProperties: "in the properties"
        case .inTable: "in a table"
        case .otherCase: "other capitals"
        case .partOfName: "part of a name"
        case .noSuchDate: "no such date"
        case .maybeNoDate: "a date?"
        case .otherYear: "another year"
        case .twoWays: "could be read two ways"
        case .otherShape: "not quite like the others"
        case .otherKindOfLine: "another kind of line"
        }
    }

    /// What marks do to the words between them.
    static func name(ofMark open: String) -> String {
        switch open {
        case "**", "__": "bold"
        case "*", "_": "italic"
        case "`": "code"
        case "==": "highlight"
        case "[[": "link"
        default: "in quotes"
        }
    }

    private static let marks = try? NSRegularExpression(pattern: #"(\*\*|__)(?=\S)(.+?)(?<=\S)\1|(`)([^`]+)`|(?<![\w*])([*_])(?=[^\s*_])([^*_]+?)(?<=\S)\5(?![\w*])|(==)(?=\S)(.+?)(?<=\S)==|(\[\[)([^\]\[]+)\]\]"#)

    /// Words as the page will draw them: the marks are taken out, and do what
    /// they do.
    @MainActor
    static func drawn(_ text: String, font: NSFont, color: NSColor, look: PageLook = .plain) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        for match in (marks?.matches(in: text, range: NSRange(location: 0, length: out.length)) ?? []).reversed() {
            guard let group = [2, 4, 6, 8, 10].first(where: { match.range(at: $0).location != NSNotFound }) else { continue }
            let words = NSMutableAttributedString(attributedString: out.attributedSubstring(from: match.range(at: group))), whole = NSRange(location: 0, length: words.length)
            switch group {
            case 2: words.addAttribute(.font, value: look.strongFont(on: font), range: whole)
            case 4: words.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: .regular), range: whole)
            case 6: words.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), range: whole)
            case 8: words.addAttribute(.backgroundColor, value: ContextTheme.color(.warn).withAlphaComponent(0.22), range: whole)
            default: words.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue], range: whole)
            }
            out.replaceCharacters(in: match.range, with: words)
        }
        return out
    }
}
