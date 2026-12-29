import Foundation

/// Every feature, in the order its items appear. A later card fills in its
/// own stub file; this list is the only place that names them.
@MainActor
enum FeatureRegistry {
    static let all: [any Feature.Type] = [
        // First, so that it lies below what the others draw on a page.
        WritingFocusFeature.self,
        WriterFeature.self, CodeFeature.self, NotesTableFeature.self, SkillFeature.self,
        PackFeature.self, AskFeature.self, FillInFeature.self, MapFeature.self, StretchFeature.self,
        LensFeature.self, DropFeature.self, CopyFeature.self, WalkthroughFeature.self,
        CoworkFeature.self, PDFAskFeature.self, WritingTabFeature.self, RefreshFeature.self,
    ]
    // Not here yet: TwiceFeature. On ordinary pages too many of its offers
    // would have done harm, because it can't tell a new name for a thing from
    // news about it.

    /// Makes a host with `features` installed (every feature by default).
    static func makeHost(_ features: [any Feature.Type] = all) -> FeatureHost {
        let host = FeatureHost()
        features.forEach { $0.install(host) }
        return host
    }
}
