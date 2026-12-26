import Foundation

/// One planned feature. It adds its menu items, header tiles, editor
/// extensions and windows to the window it is installed in, and nothing
/// else; the app never names a feature outside `FeatureRegistry`.
@MainActor
protocol Feature {
    static func install(_ host: FeatureHost)
}
