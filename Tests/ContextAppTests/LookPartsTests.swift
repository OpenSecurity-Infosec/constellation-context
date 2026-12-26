import AppKit
@testable import ContextApp
import ContextDomain
import SwiftUI
import Testing

/// The shared parts in `Apps/Context/Look`, drawn in navy and measured against
/// the canvas's colors and sizes. Nothing here opens a window.
@MainActor
@Suite(.serialized) struct LookPartsTests {
    nonisolated static let dir = ProcessInfo.processInfo.environment["CONTEXT_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    struct Sheet: View {
        @State var on = true
        @State var off = false
        @State var seg = 0
        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 6) {
                    CtxHeaderTile(icon: .eye, label: "What the AI Gets") {}
                    CtxHeaderTile(icon: .share, label: "Share", lit: true) {}
                    CtxHeaderTile(icon: .more, label: "More") {}
                }
                HStack(spacing: 8) {
                    Button("Keep") {}.buttonStyle(.ctxPrimary)
                    Button("Undo") {}.buttonStyle(.ctxOutline)
                    CtxChip(text: "Claude Code")
                }
                HStack(spacing: 20) {
                    CtxSegmented(options: [0, 1], title: { $0 == 0 ? "Table" : "Board" }, selection: $seg, label: "View")
                    CtxToggle(label: "On", isOn: $on)
                    CtxToggle(label: "Off", isOn: $off)
                }
                VStack(alignment: .leading, spacing: 12) {
                    CtxMarkRow(kind: .radio, title: "People you invite", detail: "Only the names below", chosen: true) {}
                    CtxMarkRow(kind: .radio, title: "Anyone with the link", detail: nil, chosen: false) {}
                    CtxMarkRow(kind: .checkbox, title: "Keep a copy", detail: nil, chosen: true) {}
                }
                CtxPillBar(width: 360) { Text("3 changes, still writing").foregroundStyle(Color.ctx(.text)) }
                CtxSectionLabel(text: "The page")
                CtxPageTitle(text: "General")
            }
            .padding(30)
            .frame(width: 520, height: 560, alignment: .topLeading)
            .background(Color.ctx(.window))
        }
    }

    func render(_ view: some View, size: CGSize, name: String, hasDetail: Bool = true) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view)
        // In a window, as the app draws it: that is what makes the colors true.
        let window = NSWindow(contentRect: NSRect(origin: .init(x: 100, y: 100), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.orderFront(nil)
        // SwiftUI draws after the run loop has turned a few times, and a slow
        // Mac needs many more. Draw until two pictures in a row are the same
        // and show more than the page color, instead of guessing a time.
        var rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        var last: Data?, steady = 0
        let end = ContinuousClock.now + .seconds(60)
        while steady < 3, ContinuousClock.now < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            host.layoutSubtreeIfNeeded()
            rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let now = rep.representation(using: .tiff, properties: [:])
            steady = now == last && (!hasDetail || Self.showsMoreThanOneColor(rep)) ? steady + 1 : 0
            last = now
        }
        // In sRGB, so a color in the picture is the color in the design.
        let srgb = rep.converting(to: .sRGB, renderingIntent: .perceptual) ?? rep
        // A converted copy may come back sized in pixels, not points.
        srgb.size = host.bounds.size
        if let dir = Self.dir, let png = srgb.representation(using: .png, properties: [:]) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try png.write(to: dir.appendingPathComponent("\(name).png"))
        }
        return srgb
    }

    private static func showsMoreThanOneColor(_ rep: NSBitmapImageRep) -> Bool {
        var seen = Set<[CGFloat]>()
        for x in stride(from: 0, to: rep.pixelsWide, by: max(1, rep.pixelsWide / 24)) {
            for y in stride(from: 0, to: rep.pixelsHigh, by: max(1, rep.pixelsHigh / 24)) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                seen.insert([c.redComponent, c.greenComponent, c.blueComponent])
            }
        }
        return seen.count > 1
    }

    /// The pixel as sRGB bytes, taken from the picture itself. `colorAt` reads
    /// a converted bitmap differently from one Mac to the next, and a picture
    /// of the same colors then disagrees with a swatch made the same way.
    func hex(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> String {
        let scale = Double(rep.pixelsWide) / Double(rep.size.width)
        let (px, py) = (Int(Double(x) * scale), Int(Double(y) * scale))
        guard let image = rep.cgImage, px < image.width, py < image.height,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return "nil" }
        context.draw(image, in: CGRect(x: -px, y: -(image.height - 1 - py), width: image.width, height: image.height))
        return String(format: "%02X%02X%02X", bytes[0], bytes[1], bytes[2])
    }

    /// What a token looks like in this picture path, drawn as a plain swatch.
    /// A picture made off the desktop is not exact in absolute terms, so the
    /// parts are compared with swatches made the same way.
    func swatch(_ token: ThemeToken) throws -> String {
        let rep = try render(Color.ctx(token).frame(width: 8, height: 8), size: CGSize(width: 8, height: 8), name: "look-swatch-\(token.rawValue)", hasDetail: false)
        return hex(rep, 4, 4)
    }

    /// Within one step per channel: pictures pass through a color conversion.
    func near(_ a: String, _ b: String) -> Bool {
        guard let x = UInt32(a, radix: 16), let y = UInt32(b, radix: 16) else { return false }
        return [16, 8, 0].allSatisfy { abs(Int((x >> UInt32($0)) & 0xFF) - Int((y >> UInt32($0)) & 0xFF)) <= 2 }
    }

    @Test func partsHaveTheDesignsColorsAndSizes() throws {
        let saved = ContextSettings.shared.colorTheme
        defer { ContextSettings.shared.colorTheme = saved; ContextTheme.themeChanged() }
        ContextSettings.shared.colorTheme = .navy
        ContextTheme.themeChanged()
        let rep = try render(Sheet(), size: CGSize(width: 520, height: 560), name: "look-parts")
        let (panel, accent, window, text, line) = (try swatch(.panel), try swatch(.accent), try swatch(.window), try swatch(.text), try swatch(.line))
        // Tiles: 34 square at (30, 30), 6 apart; panel fill, the lit one accent.
        #expect(near(hex(rep, 33, 33), panel), "tile fill \(hex(rep, 33, 33)) vs \(panel)")
        #expect(near(hex(rep, 30 + 34 + 6 + 3, 33), accent), "lit tile is accent")
        #expect(near(hex(rep, 30 + 34 + 2, 47), window), "the gap between tiles is the page")
        #expect(near(hex(rep, 30 + 40 * 3 - 3, 47), window), "a tile ends after 34 points")
        // Primary button: light fill, 34 high, below the tiles.
        #expect(near(hex(rep, 36, 86), text), "primary fill \(hex(rep, 36, 86)) vs \(text)")
        #expect(near(hex(rep, 36, 80 + 34 + 2), window), "the button is 34 high")
        _ = line
    }

    @Test func partsAreLabelledForVoiceOver() throws {
        _ = NSApp.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: true))
        defer { _ = NSApp.perform(NSSelectorFromString("setAccessibilityEnhancedUserInterface:"), with: NSNumber(value: false)) }
        let host = NSHostingView(rootView: Sheet())
        host.frame = NSRect(x: 0, y: 0, width: 520, height: 560)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        var labels = Set<String>()
        var seen = Set<ObjectIdentifier>()
        func walk(_ object: Any, depth: Int) {
            guard depth < 30, let obj = object as? NSObject, seen.insert(ObjectIdentifier(obj)).inserted else { return }
            for name in ["accessibilityLabel", "accessibilityTitle"] {
                let sel = NSSelectorFromString(name)
                if obj.responds(to: sel), let text = obj.perform(sel)?.takeUnretainedValue() as? String, !text.isEmpty { labels.insert(text) }
            }
            let kids = NSSelectorFromString("accessibilityChildren")
            if obj.responds(to: kids), let list = obj.perform(kids)?.takeUnretainedValue() as? [Any] { list.forEach { walk($0, depth: depth + 1) } }
            (obj as? NSView)?.subviews.forEach { walk($0, depth: depth + 1) }
        }
        walk(host, depth: 0)
        for label in ["What the AI Gets", "Share", "More", "Keep", "Undo", "Claude Code", "Table", "Board", "On", "Off", "People you invite", "Anyone with the link", "Keep a copy"] {
            #expect(labels.contains(label), "\(label) missing from \(labels.sorted())")
        }
    }

    @Test func aHiddenTileDrawsNothingButKeepsItsLabel() throws {
        let rep = try render(
            CtxHeaderTile(icon: .eye, label: "What the AI Gets", visible: false) {}
                .padding(10).background(Color.ctx(.window)),
            size: CGSize(width: 54, height: 54), name: "look-tile-hidden", hasDetail: false
        )
        for (x, y) in [(10, 10), (27, 27), (40, 40), (12, 40)] {
            #expect(near(hex(rep, x, y), try swatch(.window)), "(\(x), \(y)) is \(hex(rep, x, y))")
        }
    }

    @Test func columnsDivideAtTheDesignsLine() throws {
        let rep = try render(
            CtxTwoColumnPage { Text("left") } right: { Text("right") }
                .frame(width: 1180, height: 200).background(Color.ctx(.window)),
            size: CGSize(width: 1180, height: 200), name: "look-two-columns"
        )
        let (line, window) = (try swatch(.line), try swatch(.window))
        #expect(near(hex(rep, 640, 100), line), "the dividing line is at 640: \(hex(rep, 640, 100))")
        #expect(near(hex(rep, 639, 100), window) && near(hex(rep, 641, 100), window))
    }
}
