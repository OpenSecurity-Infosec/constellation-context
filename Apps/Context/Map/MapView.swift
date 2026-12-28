import AppKit
import ContextDomain
import QuartzCore

/// The live map on screen. It shows pictures `MapPainter` drew on another
/// thread; the only things that move are the light along a way while an AI
/// reads, and the map itself while it is dragged.
@MainActor
final class MapView: NSView {
    let model: MapModel
    /// Opens a note by its path. False when it is not there any more.
    var openNote: (String) -> Bool = { _ in false }
    var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The colors for an appearance. Only a test changes it: the look is shared
    /// by everything in the process, and a map asked for nothing is not to be
    /// drawn again because another window's test turned the theme for a while.
    var palette: (NSAppearance) -> MapPalette = { MapPalette.current($0) }

    private(set) var camera = MapCamera()
    private(set) var frameShown = MapFrame()
    /// How many pictures were asked for. A map nobody reads asks for none.
    private(set) var drawings = 0
    /// The last picture asked for is on screen.
    var isSettled: Bool { !isDrawing && !isStale && frameShown.base != nil }

    private let canvas = NSView()
    let pulses = CALayer()
    private let base = CALayer(), lit = CALayer(), mark = CAShapeLayer()
    private let rows = NSStackView()
    private let hoverName = MapHoverName()
    private var shownPalette: MapPalette?
    private var isDrawing = false, isStale = false
    private var hovered: Int? { didSet { if hovered != oldValue { showHovered() } } }
    private var press: (at: NSPoint, camera: MapCamera, isDrag: Bool)?
    private nonisolated(unsafe) var motionWatch: NSObjectProtocol?

    init(model: MapModel) {
        self.model = model
        super.init(frame: NSRect(x: 0, y: 0, width: 1180, height: 760))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        canvas.wantsLayer = true
        canvas.frame = bounds
        canvas.autoresizingMask = [.width, .height]
        addSubview(canvas)
        for layer in [base, pulses, lit, mark] {
            layer.anchorPoint = .zero
            layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "path": NSNull(), "sublayers": NSNull(), "hidden": NSNull()]
            canvas.layer?.addSublayer(layer)
        }
        mark.fillColor = nil
        mark.lineWidth = 1.5
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 8
        rows.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rows)
        hoverName.isHidden = true
        addSubview(hoverName)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 40),
            rows.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -40),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -36),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Live map of your notes")
        model.onChange = { [weak self] in self?.modelChanged() }
        motionWatch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.draw() }
        }
        modelChanged()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    deinit { motionWatch.map(NSWorkspace.shared.notificationCenter.removeObserver) }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override var wantsUpdateLayer: Bool { true }

    // MARK: - Drawing

    /// The theme changed, or the window shows for the first time.
    override func updateLayer() {
        let now = palette(effectiveAppearance)
        layer?.backgroundColor = now.sky
        window?.backgroundColor = NSColor(cgColor: now.sky)
        guard now != shownPalette else { return }
        shownPalette = now
        mark.strokeColor = now.text
        showWords()
        draw()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        draw()
    }

    override func setFrameSize(_ size: NSSize) {
        let old = frame.size
        super.setFrameSize(size)
        if size != old { draw() }
    }

    private func modelChanged() {
        showWords()
        draw()
    }

    /// Asks for a picture of how things are now. While one is being drawn the
    /// next waits, and only the last of those that wait is drawn.
    private func draw() {
        guard window != nil, let palette = shownPalette else { return }
        guard !isDrawing else { return isStale = true }
        (isDrawing, isStale) = (true, false)
        drawings += 1
        let picture = MapPicture(
            scene: model.scene, trails: model.trails, camera: camera, size: bounds.size, scale: window?.backingScaleFactor ?? 2,
            palette: palette, now: model.now, hasPulses: model.isLive && !reducesMotion())
        Task { [weak self] in
            let frame = await Task.detached(priority: .userInitiated) { MapPainter.draw(picture) }.value
            guard let self else { return }
            self.isDrawing = false
            self.show(frame, of: picture)
            if self.isStale { self.draw() }
        }
    }

    private func show(_ frame: MapFrame, of picture: MapPicture) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let pointedAt = hovered.map { frameShown.graph.nodes[$0] }
        frameShown = frame
        hovered = pointedAt.flatMap { $0.kind == .tag ? frame.graph.ring($0.key) : frame.graph.note($0.key) }
        for (layer, image) in [(base, frame.base), (lit, frame.lit)] {
            layer.contentsScale = picture.scale
            layer.frame = CGRect(origin: .zero, size: picture.size)
            layer.contents = image
        }
        light(frame.pulses, height: picture.size.height)
        CATransaction.commit()
        showHovered()
    }

    /// One short piece of light for each part of a way, again and again. Those
    /// that run go on where they are when the map is turned.
    private func light(_ wanted: [MapFrame.Pulse], height: CGFloat) {
        var layers = (pulses.sublayers ?? []).compactMap { $0 as? CAShapeLayer }
        while layers.count > wanted.count { layers.removeLast().removeFromSuperlayer() }
        for (index, pulse) in wanted.enumerated() {
            if index == layers.count {
                let layer = CAShapeLayer()
                layer.actions = ["path": NSNull(), "strokeStart": NSNull(), "strokeEnd": NSNull(), "opacity": NSNull(), "position": NSNull(), "lineWidth": NSNull()]
                layer.fillColor = nil
                layer.lineCap = .round
                layer.opacity = 0
                pulses.addSublayer(layer)
                layers.append(layer)
            }
            let layer = layers[index]
            layer.strokeColor = shownPalette?.pulse
            if pulse.isRing {
                // Around its own middle, so that it can grow.
                let box = pulse.path.boundingBoxOfPath
                (layer.position, layer.lineWidth) = (CGPoint(x: box.midX, y: height - box.midY), 1)
                layer.path = CGPath(ellipseIn: CGRect(x: -box.width / 2, y: -box.height / 2, width: box.width, height: box.height), transform: nil)
            } else {
                (layer.position, layer.lineWidth, layer.path) = (.zero, 2.4, Self.upright(pulse.path, height))
            }
            let run = "\(pulse.isRing) \(pulse.delay)"
            if layer.value(forKey: "runs") as? String != run {
                layer.setValue(run, forKey: "runs")
                layer.add(pulse.isRing ? Self.spread() : Self.run(after: pulse.delay), forKey: "run")
            }
        }
    }

    /// The painter counts from the top, layers from the bottom.
    private static func upright(_ path: CGPath, _ height: CGFloat) -> CGPath? {
        var turn = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
        return path.copy(using: &turn)
    }

    /// How long until the light sets out again.
    static let round = 4.2

    private static func steps(_ key: String, _ values: [Double], _ times: [NSNumber], _ mode: CAAnimationCalculationMode = .linear) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: key)
        (animation.values, animation.keyTimes, animation.calculationMode, animation.duration) = (values, times, mode, round)
        return animation
    }

    /// All rounds begin together, also of lines that came later, so that the
    /// light goes from each line on to the next.
    private static func again(after delay: Double, _ animations: [CAAnimation]) -> CAAnimation {
        let group = CAAnimationGroup()
        (group.animations, group.duration, group.repeatCount) = (animations, round, .infinity)
        group.beginTime = (CACurrentMediaTime() / round).rounded(.down) * round + delay
        return group
    }

    /// For a note that no line leads to: a ring that grows and is gone.
    private static func spread() -> CAAnimation {
        again(after: 0, [steps("transform.scale", [1, 3.4, 3.4], [0, 0.3, 1]), steps("opacity", [0.9, 0, 0], [0, 0.3, 1])])
    }

    /// Along the way in a fifth of the time, and then dark for the rest.
    private static func run(after delay: Double) -> CAAnimation {
        again(after: delay, [
            steps("strokeEnd", [0, 1, 1], [0, 0.182, 1]), steps("strokeStart", [0, 0, 1, 1], [0, 0.018, 0.2, 1]),
            steps("opacity", [1, 0], [0, 0.2, 1], .discrete),
        ])
    }

    /// What moves by itself right now.
    var moving: Int { (pulses.sublayers ?? []).filter { !($0.animationKeys() ?? []).isEmpty }.count }

    // MARK: - In words

    /// The lines at the bottom: what each reader did, or why there is nothing.
    private(set) var lines: [String] = []

    private func showWords() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let palette = shownPalette else { return }
        let text = NSColor(cgColor: palette.text) ?? .labelColor, quiet = NSColor(cgColor: palette.label) ?? .secondaryLabelColor
        let font = NSFont.systemFont(ofSize: 15)
        lines = []
        // The window has room for four lines.
        let said = model.trails.count > 4 ? 3 : 4
        for trail in model.trails.prefix(said) {
            let color = palette.readers[trail.reader.color % palette.readers.count]
            let line = NSMutableAttributedString(string: trail.reader.name, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: text])
            line.append(NSAttributedString(string: "\u{2002}", attributes: [.font: font]))
            for words in trail.words {
                line.append(NSAttributedString(string: words.text, attributes: [.font: font, .foregroundColor: words.isTag ? NSColor(cgColor: color) ?? text : text]))
            }
            if let ago = MapModel.ago(trail.last, now: model.now) {
                line.append(NSAttributedString(string: "\u{2002}" + ago, attributes: [.font: font, .foregroundColor: quiet]))
            }
            add(line, color)
        }
        let more = model.trails.count - said
        let unsaid = more > 0 ? "\(more) more \(more == 1 ? "way is" : "ways are") on the map" : nil
        for said in [unsaid, model.notice?.text, model.remark].compactMap({ $0 }) {
            add(NSAttributedString(string: said, attributes: [.font: font, .foregroundColor: quiet]), nil)
        }
        setAccessibilityValue(lines.joined(separator: "\n"))
    }

    private func add(_ line: NSAttributedString, _ color: CGColor?) {
        lines.append(line.string)
        let field = MapLineLabel(labelWithAttributedString: line)
        field.maximumNumberOfLines = model.trails.count > 2 ? 1 : 2
        field.lineBreakMode = .byTruncatingTail
        field.cell?.wraps = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.toolTip = line.string
        guard let color else { return rows.addArrangedSubview(field) }
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = color
        dot.layer?.cornerRadius = 4.5
        let row = NSView()
        for view in [dot, field] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 9), dot.heightAnchor.constraint(equalToConstant: 9),
            dot.leadingAnchor.constraint(equalTo: row.leadingAnchor), dot.centerYAnchor.constraint(equalTo: row.topAnchor, constant: 11),
            field.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 20), field.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            field.topAnchor.constraint(equalTo: row.topAnchor, constant: 2), field.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -2),
        ])
        rows.addArrangedSubview(row)
    }

    // MARK: - Turning it, and opening a note

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { point(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { hovered = nil }

    private func point(at place: NSPoint) {
        hovered = frameShown.node(at: place)
        (hovered.map { frameShown.graph.nodes[$0].kind == .note } == true ? NSCursor.pointingHand : .openHand).set()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        press = (convert(event.locationInWindow, from: nil), camera, false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard var press else { return }
        let place = convert(event.locationInWindow, from: nil)
        let x = place.x - press.at.x, y = place.y - press.at.y
        guard press.isDrag || hypot(x, y) > 3 else { return }
        press.isDrag = true
        self.press = press
        hovered = nil
        NSCursor.closedHand.set()
        var next = press.camera
        next.drag(x: x, y: y)
        turn(to: next)
    }

    override func mouseUp(with event: NSEvent) {
        defer { press = nil }
        let place = convert(event.locationInWindow, from: nil)
        if press?.isDrag == false, let node = frameShown.node(at: place) { open(node) }
        point(at: place)
    }

    override func keyDown(with event: NSEvent) {
        // Esc, as in the other small windows.
        if event.keyCode == 53 { window?.performClose(nil); return }
        var next = camera
        switch event.specialKey {
        case .leftArrow: next.drag(x: -24, y: 0)
        case .rightArrow: next.drag(x: 24, y: 0)
        case .upArrow: next.drag(x: 0, y: -24)
        case .downArrow: next.drag(x: 0, y: 24)
        default: return super.keyDown(with: event)
        }
        turn(to: next)
    }

    func turn(to next: MapCamera) {
        guard next != camera else { return }
        camera = next
        draw()
    }

    private func open(_ index: Int) {
        let node = frameShown.graph.nodes[index]
        if node.kind == .note, !openNote(node.key) { NSSound.beep() }
    }

    /// The name of what is under the pointer, unless it stands there already.
    private func showHovered() {
        guard let hovered, frameShown.points.indices.contains(hovered), let palette = shownPalette else {
            hoverName.isHidden = true
            return mark.isHidden = true
        }
        let at = frameShown.points[hovered], node = frameShown.graph.nodes[hovered]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mark.isHidden = false
        mark.path = Self.upright(CGPath(ellipseIn: CGRect(x: at.x - 9, y: at.y - 9, width: 18, height: 18), transform: nil), bounds.height)
        CATransaction.commit()
        let isNamed = frameShown.labels.contains { $0.node == hovered }
        guard node.kind == .tag || !isNamed else { return hoverName.isHidden = true }
        hoverName.show(node.kind == .tag ? "\(node.name), \(node.notes) \(node.notes == 1 ? "note" : "notes")" : node.name, at: at, in: bounds, palette)
    }

    // MARK: - VoiceOver

    /// What the readers did, and each note they read as a button that opens it.
    override func accessibilityChildren() -> [Any]? {
        let notes = frameShown.litNotes.prefix(60).map { index -> MapNoteButton in
            let at = frameShown.points[index], node = frameShown.graph.nodes[index]
            let button = MapNoteButton { [weak self] in if self?.openNote(node.key) == false { NSSound.beep() } }
            button.setAccessibilityParent(self)
            button.setAccessibilityLabel(node.name)
            button.setAccessibilityFrameInParentSpace(NSRect(x: at.x - 9, y: bounds.height - at.y - 9, width: 18, height: 18))
            return button
        }
        return rows.arrangedSubviews + Array(notes)
    }
}

private final class MapNoteButton: NSAccessibilityElement {
    private let press: @MainActor () -> Void

    @MainActor init(_ press: @escaping @MainActor () -> Void) {
        self.press = press
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityHelp("Opens the note")
    }

    override func accessibilityPerformPress() -> Bool {
        let press = press
        MainActor.assumeIsolated { press() }
        return true
    }
}

/// Lets the pointer through, so that the map can be dragged under it.
private final class MapLineLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class MapHoverName: NSView {
    private let field = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        field.font = .systemFont(ofSize: 13)
        field.lineBreakMode = .byTruncatingTail
        addSubview(field)
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ name: String, at point: CGPoint, in room: NSRect, _ palette: MapPalette) {
        field.stringValue = name
        field.textColor = NSColor(cgColor: palette.text)
        layer?.backgroundColor = palette.raised
        field.sizeToFit()
        let width = min(field.frame.width, 320)
        field.frame = NSRect(x: 8, y: 4, width: width, height: field.frame.height)
        let size = NSSize(width: width + 16, height: field.frame.height + 8)
        var origin = NSPoint(x: point.x + 14, y: point.y - size.height / 2)
        if origin.x + size.width > room.maxX - 8 { origin.x = point.x - 14 - size.width }
        frame = NSRect(origin: NSPoint(x: max(origin.x, 8), y: min(max(origin.y, 8), room.maxY - size.height - 8)), size: size)
        isHidden = false
    }
}
