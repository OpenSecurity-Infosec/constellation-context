import AppKit
import ContextDomain
import SwiftUI

/// Look changes made from the canvas: raw or styled Markdown, and text size.
@MainActor
enum CanvasLook {
    static func toggleRaw() {
        ContextSettings.shared.markdownRaw.toggle()
        ContextSettings.shared.save()
        ThemeRelayer.lookChanged()
    }

    static func adjustTextSize(by step: CGFloat) {
        let size = min(22, max(11, ContextSettings.shared.fontSize + step))
        guard size != ContextSettings.shared.fontSize else { return }
        ContextSettings.shared.fontSize = size
        ContextSettings.shared.save()
        ThemeRelayer.lookChanged()
    }
}

/// Formatting commands and their keys, shared by the menu bar's Format menu
/// and the canvas's format menu.
extension MarkdownFormat {
    var key: (String, NSEvent.ModifierFlags)? {
        switch self {
        case .heading1: ("1", [.command, .option])
        case .heading2: ("2", [.command, .option])
        case .heading3: ("3", [.command, .option])
        case .body: ("0", [.command, .option])
        case .bold: ("b", .command)
        case .italic: ("i", .command)
        case .strikethrough: ("x", [.command, .shift])
        case .task: ("t", [.command, .shift])
        case .code, .bullet, .quote: nil
        }
    }

    /// Groups, in menu order.
    static let groups: [[MarkdownFormat]] = [
        [.heading1, .heading2, .heading3, .body],
        [.bold, .italic, .strikethrough, .code],
        [.bullet, .task, .quote],
    ]

    /// Menu-bar items. They go to the first responder, so they act on
    /// whichever canvas has focus and disable themselves elsewhere.
    static func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        for group in groups {
            if !items.isEmpty { items.append(.separator()) }
            for format in group {
                let item = NSMenuItem(title: format.title, action: #selector(ContextTextView.applyMarkdownFormat(_:)), keyEquivalent: format.key?.0 ?? "")
                item.keyEquivalentModifierMask = format.key?.1 ?? []
                item.representedObject = format.rawValue
                items.append(item)
            }
        }
        items.append(.separator())
        let raw = NSMenuItem(title: "Show Raw Markdown", action: #selector(ContextTextView.toggleRawMarkdown(_:)), keyEquivalent: "r")
        raw.keyEquivalentModifierMask = [.command, .shift]
        items.append(raw)
        items.append(NSMenuItem(title: "Bigger", action: #selector(ContextTextView.makeTextBigger(_:)), keyEquivalent: "+"))
        items.append(NSMenuItem(title: "Smaller", action: #selector(ContextTextView.makeTextSmaller(_:)), keyEquivalent: "-"))
        return items
    }

    /// The shortcut as menus show it, for the canvas menu's labels.
    var shortcutLabel: String {
        guard let (key, mods) = key else { return "" }
        var s = ""
        if mods.contains(.control) { s += "⌃" }
        if mods.contains(.option) { s += "⌥" }
        if mods.contains(.shift) { s += "⇧" }
        if mods.contains(.command) { s += "⌘" }
        return s + key.uppercased()
    }
}

/// The canvas's bottom-right controls: a format menu and the raw/styled
/// switch. A faint watermark that brightens in the bottom hover band.
struct CanvasControls: View {
    var raw: Bool

    var body: some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(Array(MarkdownFormat.groups.enumerated()), id: \.offset) { index, group in
                    if index > 0 { Divider() }
                    ForEach(group, id: \.self) { format in
                        Button(format.shortcutLabel.isEmpty ? format.title : "\(format.title)    \(format.shortcutLabel)") {
                            ContextTextView.active?.apply(format)
                        }
                    }
                }
                Divider()
                Button("Bigger    ⌘+") { CanvasLook.adjustTextSize(by: 1) }
                Button("Smaller    ⌘-") { CanvasLook.adjustTextSize(by: -1) }
            } label: {
                Image(systemName: "textformat")
                    .font(.system(size: 12))
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Format")
            .accessibilityIdentifier("canvas.format")

            Button {
                CanvasLook.toggleRaw()
            } label: {
                Image(systemName: raw ? "text.alignleft" : "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 11))
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(raw ? "Show styled (⇧⌘R)" : "Show raw Markdown (⇧⌘R)")
            .accessibilityIdentifier("canvas.raw")
        }
        .foregroundStyle(.secondary)
    }
}
