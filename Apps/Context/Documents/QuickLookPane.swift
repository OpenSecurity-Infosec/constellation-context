import Foundation
import QuickLookUI
import SwiftUI

/// A read-only preview for files Context does not edit here: Word files and
/// anything recognised as "other". The preview is an embedded
/// `QLPreviewView`; nothing is written beside the file, and this view never
/// touches the disk, `NSWorkspace` or the network itself.
///
/// The host window owns everything else and passes in:
///
/// - `url`: the file to preview. The host gives it a URL for the version it
///   opened; this view only hands it to Quick Look.
/// - `externalButtonTitle`: the button's label, resolved by the host, for
///   example `QuickLookPane.title(isWord: true, defaultAppName: nil)` for a
///   Word file, or the same call with the default app's name for "other".
/// - `onOpenExternally`: called when the button is pressed. The host opens
///   `url` in Word (found through `NSWorkspace`) or in its default app.
///   Keeping the call in the host keeps this view a view.
struct QuickLookPane: View {
    let url: URL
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

    var body: some View {
        VStack(spacing: 0) {
            QuickLookRepresentable(url: url)
                .accessibilityLabel("Preview of \(url.lastPathComponent)")
            HStack {
                Spacer()
                Button(externalButtonTitle) { onOpenExternally() }
                    .accessibilityLabel(externalButtonTitle)
            }
            .padding(8)
        }
    }
}

/// `QLPreviewView` showing one file. Internal so tests can build it without
/// a window and check which URL it was given.
struct QuickLookRepresentable: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        Self.makeView(url: url)
    }

    func updateNSView(_ nsView: QLPreviewView, context: Context) {
        Self.setItem(url, on: nsView)
    }

    static func makeView(url: URL) -> QLPreviewView {
        let view = QLPreviewView()
        view.previewItem = url as NSURL
        return view
    }

    static func setItem(_ url: URL, on view: QLPreviewView) {
        if (view.previewItem as? NSURL) != url as NSURL {
            view.previewItem = url as NSURL
        }
    }
}
