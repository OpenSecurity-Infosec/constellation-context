import ContextDomain
import ContextVault
import SwiftUI

/// A skill's text, read and not edited: its headings, paragraphs, lists and
/// code. The file is never changed by being shown.
struct SkillBody: View {
    var text: String
    /// The skills there are: a link to one has a color of its own.
    var skills: Set<String>
    var imageURL: (String) -> URL?
    var follow: (String) -> Void

    static var size: CGFloat { 17 * scale }
    static var scale: CGFloat { ContextSettings.shared.fontSize / 18 }

    var body: some View {
        let blocks = SkillBlock.blocks(text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                view(block).padding(.top, index == 0 ? 0 : SkillBlock.gap(blocks[index - 1], block) * Self.scale)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "context-wiki", let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "target" })?.value else { return .systemAction }
            follow(target)
            return .handled
        })
    }

    @ViewBuilder
    private func view(_ block: SkillBlock) -> some View {
        switch block {
        case .heading(let level, let words):
            line(words, size: (level == 1 ? 21 : 18) * Self.scale, height: (level == 1 ? 31 : 27) * Self.scale, weight: .semibold)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let words):
            line(words, size: Self.size, height: 28 * Self.scale)
        case .check(let words, let done, let depth):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(Color.ctx(.tertiary), lineWidth: 1)
                    .overlay { if done { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.ctx(.secondary)) } }
                    .frame(width: CtxMetrics.mark, height: CtxMetrics.mark)
                    .padding(.top, (24 * Self.scale - CtxMetrics.mark) / 2)
                    .accessibilityLabel(done ? "Done" : "To check")
                line(words, size: Self.size, height: 24 * Self.scale)
            }
            .padding(.leading, CGFloat(depth) * 24)
            // Not a switch: a tick here would be in the skill for every AI.
            .help("For the AI to go through. \u{2318}E changes the list.")
        case .item(let mark, let words, let depth):
            HStack(alignment: .top, spacing: 10) {
                line(mark, size: Self.size, height: 28 * Self.scale).foregroundStyle(Color.ctx(.secondary)).frame(minWidth: 16, alignment: .leading).fixedSize()
                line(words, size: Self.size, height: 28 * Self.scale)
            }
            .padding(.leading, CGFloat(depth) * 24)
        case .quote(let words):
            line(words, size: Self.size, height: 28 * Self.scale, color: .secondary)
                .padding(.leading, 14)
                .overlay(alignment: .leading) { Rectangle().fill(Color.ctx(.line)).frame(width: 2) }
        case .code(let code):
            Text(code)
                .font(.system(size: 14 * Self.scale, design: .monospaced))
                .foregroundStyle(Color.ctx(.text))
                .lineSpacing(4)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.ctx(.panel), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .rule:
            Rectangle().fill(Color.ctx(.line)).frame(height: 1).accessibilityHidden(true)
        case .image(let source):
            CanvasReader(text: source, imageURL: imageURL)
        }
    }

    private func line(_ words: String, size: CGFloat, height: CGFloat, weight: Font.Weight = .regular, color: ThemeToken = .text) -> some View {
        Text(styled(words))
            .font(.system(size: size, weight: weight))
            .foregroundStyle(Color.ctx(color))
            .modifier(SkillLine(size: size, height: height))
    }

    /// `[[name]]` and web links can be pressed; bold, code and the rest are set.
    private func styled(_ words: String) -> AttributedString {
        guard var text = try? AttributedString(
            markdown: CanvasReader.linkedMarkdown(words), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return AttributedString(words) }
        for run in text.runs {
            guard let url = run.link else { continue }
            let target = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "target" }?.value
            let isSkill = url.scheme == "context-wiki" && target.map { skills.contains($0.components(separatedBy: "|")[0]) } == true
            text[run.range].foregroundColor = Color.ctx(isSkill ? .strategy : .accent)
        }
        return text
    }
}

/// Lines `height` apart with the words in the middle of each, as the boards
/// set them; a font's own line is less.
struct SkillLine: ViewModifier {
    var size: CGFloat
    var height: CGFloat

    func body(content: Content) -> some View {
        let extra = max(0, height - ContextTheme.naturalLine(.systemFont(ofSize: size)))
        content.lineSpacing(extra).padding(.vertical, extra / 2).fixedSize(horizontal: false, vertical: true)
    }
}

/// The few kinds of Markdown a skill is made of.
enum SkillBlock: Equatable {
    case heading(Int, String)
    case paragraph(String)
    case check(String, done: Bool, depth: Int)
    case item(mark: String, String, depth: Int)
    case quote(String)
    case code(String)
    case rule
    /// `![[picture.png]]` or `![](picture.png)`, alone on its line.
    case image(String)

    private var isListed: Bool {
        switch self {
        case .check, .item: true
        default: false
        }
    }

    /// Room between two of them, in points at text size 18.
    static func gap(_ before: SkillBlock, _ after: SkillBlock) -> CGFloat {
        if case .heading = after { return 18 }
        if case .heading = before { if case .check = after { return 7 } else { return 5 } }
        if case .check = before, case .check = after { return 10 }
        return before.isListed && after.isListed ? 4 : 14
    }

    static func blocks(_ text: String) -> [SkillBlock] {
        var blocks: [SkillBlock] = [], words: [String] = [], quoted: [String] = []
        var code: (fence: String, lines: [String])?
        func end() {
            if !words.isEmpty { blocks.append(.paragraph(words.joined(separator: "\n"))); words = [] }
            if !quoted.isEmpty { blocks.append(.quote(quoted.joined(separator: "\n"))); quoted = [] }
        }
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = code {
                if trimmed.hasPrefix(open.fence), trimmed.allSatisfy({ $0 == open.fence.first }) {
                    blocks.append(.code(open.lines.joined(separator: "\n")))
                    code = nil
                } else { code?.lines.append(line) }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                end()
                code = (String(trimmed.prefix { $0 == trimmed.first }), [])
            } else if trimmed.isEmpty {
                end()
            } else if let heading = heading(trimmed) {
                end()
                blocks.append(heading)
            } else if trimmed.count >= 3, let mark = trimmed.first, "-*_".contains(mark), trimmed.allSatisfy({ $0 == mark || $0 == " " }) {
                end()
                blocks.append(.rule)
            } else if let item = item(line, trimmed) {
                end()
                blocks.append(item)
            } else if trimmed.hasPrefix(">") {
                if !words.isEmpty { end() }
                quoted.append(trimmed.dropFirst().trimmingCharacters(in: .whitespaces))
            } else if trimmed.hasPrefix("!["), trimmed.hasSuffix("]]") || trimmed.hasSuffix(")"), !trimmed.dropFirst(2).contains("![") {
                end()
                blocks.append(.image(trimmed))
            } else {
                if !quoted.isEmpty { end() }
                words.append(trimmed)
            }
        }
        // A fence that was never closed still holds text.
        if let code { blocks.append(.code(code.lines.joined(separator: "\n"))) }
        end()
        return blocks
    }

    private static func heading(_ line: String) -> SkillBlock? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level), line.dropFirst(level).first == " " else { return nil }
        return .heading(level, line.dropFirst(level).trimmingCharacters(in: .whitespaces))
    }

    private static func item(_ line: String, _ trimmed: String) -> SkillBlock? {
        let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        let depth = min(6, (indent + 1) / 2)
        if ["- ", "* ", "+ "].contains(where: trimmed.hasPrefix) {
            let rest = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
            for (box, done) in [("[ ] ", false), ("[x] ", true), ("[X] ", true)] where rest.hasPrefix(box) {
                return .check(String(rest.dropFirst(4)).trimmingCharacters(in: .whitespaces), done: done, depth: depth)
            }
            return .item(mark: "\u{2022}", rest, depth: depth)
        }
        let digits = trimmed.prefix { $0.isASCII && $0.isNumber }
        guard (1...9).contains(digits.count), let mark = trimmed.dropFirst(digits.count).first, mark == "." || mark == ")",
              trimmed.dropFirst(digits.count + 1).first == " " else { return nil }
        return .item(mark: digits + ".", trimmed.dropFirst(digits.count + 2).trimmingCharacters(in: .whitespaces), depth: depth)
    }
}
