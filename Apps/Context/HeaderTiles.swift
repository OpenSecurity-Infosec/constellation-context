import SwiftUI

/// The header's tile geometry, kept as one name for the tests and the menus
/// that pop under a tile. The drawing is `CtxHeaderTile` in `Look/`.
enum HeaderTileLook {
    static let size = CGSize(width: CtxMetrics.tile, height: CtxMetrics.tile)
    static let spacing = CtxMetrics.tileGap
}
