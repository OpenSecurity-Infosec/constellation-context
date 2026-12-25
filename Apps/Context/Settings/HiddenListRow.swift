import AppKit
import ContextDomain
import ContextVault
import SwiftUI

/// "No AI ever sees": the tags and folders the person listed, each with a way
/// to take it out, and one button to add another.
struct HiddenListRow: View {
    @Bindable var model: SettingsPanelModel
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SettingsPanelModel.title(for: "ais.noAIEverSees"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            ChipLines(spacing: 8) {
                ForEach(model.hiddenRows) { row in
                    HiddenChip(row: row) { model.removeHidden(row) }
                }
                if model.isAddingHiddenTag { tagField } else { addButton }
            }
            if let error = model.hiddenError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.ais.hidden.error")
            }
            if let problem = model.hiddenProblem {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(Color.ctxWarning)
                        .accessibilityHidden(true)
                    Text(problem)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("settings.ais.hidden.problem")
                }
                .font(.caption)
                if !model.knowsHiddenList {
                    Button("Use This List") { model.useHiddenList() }
                        .accessibilityIdentifier("settings.ais.hidden.use")
                }
            }
            Text("A tag, or a folder with all that is in it. For every AI these notes aren't there.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { model.refreshHiddenList() }
    }

    private var addButton: some View {
        Menu {
            Button("Add a Tag…") { startTag() }
                .accessibilityIdentifier("settings.ais.hidden.addTag")
            Button("Add a Folder…") { chooseFolder() }
                .accessibilityIdentifier("settings.ais.hidden.addFolder")
        } label: {
            Image(systemName: "plus")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(minWidth: 28, minHeight: 28)
        .accessibilityIdentifier("settings.ais.hidden.add")
        .accessibilityLabel("Add a tag or folder no AI ever sees")
        .help("Add a tag or a folder")
    }

    private var tagField: some View {
        TextField("#client", text: $model.hiddenTagDraft)
            .textFieldStyle(.roundedBorder)
            .frame(width: 140, height: 28)
            .focused($isTyping)
            .onAppear { isTyping = true }
            .onSubmit { addTag() }
            .onExitCommand { stopTag() }
            .onChange(of: isTyping) { was, now in
                if was, !now, model.hiddenTagDraft.isEmpty { stopTag() }
            }
            .accessibilityIdentifier("settings.ais.hidden.newTag")
            .accessibilityLabel("Tag no AI ever sees")
    }

    private func startTag() {
        model.hiddenError = nil
        model.isAddingHiddenTag = true
    }

    private func addTag() {
        guard !model.hiddenTagDraft.isEmpty else { return stopTag() }
        if model.addHiddenTag(model.hiddenTagDraft) { model.isAddingHiddenTag = false }
    }

    private func stopTag() {
        model.hiddenTagDraft = ""
        model.hiddenError = nil
        model.isAddingHiddenTag = false
    }

    private func chooseFolder() {
        guard let vault = model.hiddenPlace.vault() else { return }
        let limits = VaultFoldersOnly(vault: vault)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.directoryURL = vault.root
        panel.delegate = limits
        panel.message = "Choose a folder in your vault that no AI ever sees"
        panel.prompt = "Add"
        let answer = withExtendedLifetime(limits) { panel.runModal() }
        guard answer == .OK, let url = panel.url else { return }
        model.addHiddenFolder(url)
    }
}

/// Keeps an open panel in the vault.
@MainActor
final class VaultFoldersOnly: NSObject, NSOpenSavePanelDelegate {
    private let vault: BaseVault

    init(vault: BaseVault) { self.vault = vault }

    func allows(_ url: URL) -> Bool { HiddenFromAIs.Entry(folder: url, in: vault) != nil }

    func panel(_ sender: Any, shouldEnable url: URL) -> Bool { allows(url) }

    func panel(_ sender: Any, validate url: URL) throws {
        guard !allows(url) else { return }
        throw CocoaError(.userCancelled, userInfo: [NSLocalizedDescriptionKey: "Choose a folder inside your vault."])
    }

    func panel(_ sender: Any, didChangeToDirectoryURL url: URL?) {
        guard let url, url.resolvingSymlinksInPath().path != vault.root.resolvingSymlinksInPath().path, !allows(url) else { return }
        (sender as? NSOpenPanel)?.directoryURL = vault.root
    }
}

private struct HiddenChip: View {
    let row: SettingsPanelModel.HiddenRow
    let remove: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(row.title)
                .font(.system(size: 14))
                .lineLimit(1)
                .truncationMode(.middle)
            if !row.isFixed {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                .help("Remove \(row.title)")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, row.isFixed ? 10 : 5)
        .frame(height: 28)
        .frame(maxWidth: 260)
        .fixedSize(horizontal: true, vertical: false)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.05)))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(row.isMissing || row.entry == nil ? Color.ctxWarning : Color.primary.opacity(0.22)))
        .focusable(!row.isFixed)
        .focused($isFocused)
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in
            remove()
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
        .accessibilityHint(row.isFixed ? "" : "Press Delete to remove it")
        .accessibilityIdentifier("settings.ais.hidden.\(row.line)")
        .modifier(Removable(isFixed: row.isFixed, remove: remove))
    }

    private struct Removable: ViewModifier {
        let isFixed: Bool
        let remove: () -> Void

        func body(content: Content) -> some View {
            if isFixed { content } else { content.accessibilityAction(named: "Remove", remove) }
        }
    }
}

/// Chips in a line, and in as many lines as they need.
private struct ChipLines: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let places = places(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: places.map(\.maxX).max() ?? 0, height: places.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, place) in zip(subviews, places(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + place.minX, y: bounds.minY + place.minY), proposal: ProposedViewSize(place.size))
        }
    }

    private func places(_ views: Subviews, width: CGFloat) -> [CGRect] {
        var at = CGPoint.zero, line: CGFloat = 0
        return views.map { view in
            let size = view.sizeThatFits(.unspecified)
            if at.x > 0, at.x + size.width > width { (at, line) = (CGPoint(x: 0, y: at.y + line + spacing), 0) }
            defer { at.x += size.width + spacing; line = max(line, size.height) }
            return CGRect(origin: at, size: CGSize(width: min(size.width, width), height: size.height))
        }
    }
}
