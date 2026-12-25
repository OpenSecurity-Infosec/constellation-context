import ContextDomain
import QuickLookUI
import SwiftUI

/// A read-only view of a file Context does not edit here: a Quick Look
/// preview for the few kinds that can't reach the network, and the name,
/// kind and size for everything else.
///
/// Quick Look runs web pages, drawings and links, so opening a stranger's
/// file could tell them it was opened. `canPreview` is therefore a list of
/// what is allowed. Add a kind only with a case in `QuickLookNetworkTests`.
///
/// The host window has already recognised the file and passes in what it
/// knows, so this view never touches the disk, `NSWorkspace` or the network:
///
/// - `file`: the opened file. Its name, format and size are used.
/// - `externalButtonTitle`: from `QuickLookPane.title(isWord:defaultAppName:)`.
/// - `onOpenExternally`: the host opens the file in Word or its default app.
struct QuickLookPane: View {
    let file: DocumentFile
    let externalButtonTitle: String
    let onOpenExternally: () -> Void

    /// "Open in Word" for a Word file; otherwise "Open in <app>", falling
    /// back to "Open Externally" when the host could not name an app.
    static func title(isWord: Bool, defaultAppName: String?) -> String {
        if isWord { return "Open in Word" }
        if let defaultAppName, !defaultAppName.isEmpty {
            return "Open in \(defaultAppName)"
        }
        return "Open Externally"
    }

    /// Quick Look goes by the name and Context by the bytes. Both must agree,
    /// or a web page that starts like a picture would open as a web page.
    static func canPreview(name: String, format: DocumentFormat) -> Bool {
        let names: Set<String> = switch format {
        case .docx: ["docx"]
        case .pdf: ["pdf"]
        case .png: ["png"]
        case .jpeg: ["jpg", "jpeg"]
        case .gif: ["gif"]
        case .tiff: ["tif", "tiff"]
        case .heic: ["heic"]
        default: []
        }
        return names.contains((name as NSString).pathExtension.lowercased())
    }

    /// "Word file, 12 KB". Other files are named by their extension.
    static func summary(name: String, kind: DocumentKind, size: Int) -> String {
        let ending = (name as NSString).pathExtension.uppercased()
        let what = kind == .word ? "Word file" : ending.isEmpty || ending.count > 10 ? "File" : "\(ending) file"
        return "\(what), \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))"
    }

    var body: some View {
        VStack(spacing: 0) {
            if let preview = QuickLookRepresentable(file: file) {
                preview.accessibilityLabel("Preview of \(file.name)")
            } else {
                VStack(spacing: 6) {
                    Text(file.name).font(.headline).lineLimit(2).truncationMode(.middle)
                    Text(Self.summary(name: file.name, kind: file.kind, size: file.size)).foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .combine)
            }
            HStack {
                Spacer()
                Button(externalButtonTitle) { onOpenExternally() }
                    .accessibilityLabel(externalButtonTitle)
            }
            .padding(8)
        }
    }
}

/// `QLPreviewView` showing one file. It can't be made for a file that
/// `canPreview` refuses.
struct QuickLookRepresentable: NSViewRepresentable {
    let url: URL

    init?(file: DocumentFile) {
        guard QuickLookPane.canPreview(name: file.name, format: file.format) else { return nil }
        url = file.url
    }

    func makeNSView(context: Context) -> QLPreviewView { makeView() }

    func updateNSView(_ view: QLPreviewView, context: Context) { show(on: view) }

    func makeView() -> QLPreviewView {
        let view = QLPreviewView()
        view.previewItem = url as NSURL
        return view
    }

    func show(on view: QLPreviewView) {
        if (view.previewItem as? NSURL) != url as NSURL {
            view.previewItem = url as NSURL
        }
    }
}
