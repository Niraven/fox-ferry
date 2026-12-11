import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
#endif

#if canImport(AppKit)
import AppKit
import QuartzCore
import SwiftUI
#endif

/// Placement math for the Edge Drop Shelf. Kept free of AppKit so the geometry
/// can be checked without a window server.
enum EdgeDropGeometry {
    enum Edge: Sendable, Equatable {
        case left, right
    }

    static let peekSize = CGSize(width: 58, height: 156)
    static let armedSize = CGSize(width: 288, height: 156)
    static let approachDistance: CGFloat = 104

    /// How far the window extends past the physical bezel. Hit testing treats
    /// the maximum edge as exclusive, so this keeps the outer pixels inside.
    static let bezelOverhang: CGFloat = 2

    /// Vertical glide shared by the notch and the window. Matches the armed spring.
    static let springResponse = 0.34
    static let springDamping = 0.66

    /// Space kept between the shelf and the top and bottom of the usable screen.
    static let padding: CGFloat = 12

    /// True when `point` is within `threshold` of `edge`, including up to
    /// `bezelOverhang` outside that edge. Points farther outside, and any point
    /// outside the screen's vertical span, do not match. A negative threshold
    /// never matches.
    static func isNearEdge(_ point: CGPoint, in screenFrame: CGRect,
                           edge: Edge, threshold: CGFloat = 28) -> Bool {
        guard threshold >= 0,
              point.y >= screenFrame.minY, point.y <= screenFrame.maxY else { return false }
        switch edge {
        case .left:
            guard point.x >= screenFrame.minX - bezelOverhang,
                  point.x <= screenFrame.maxX else { return false }
            return point.x - screenFrame.minX <= threshold
        case .right:
            guard point.x >= screenFrame.minX,
                  point.x <= screenFrame.maxX + bezelOverhang else { return false }
            return screenFrame.maxX - point.x <= threshold
        }
    }

    /// True when a pointer at `point` should expand the shelf so the drop can land.
    static func shouldArm(_ point: CGPoint, edge: Edge, screen: CGRect) -> Bool {
        isNearEdge(point, in: screen, edge: edge, threshold: approachDistance)
    }

    /// A neighboring display sharing the side makes it an internal seam.
    static func isOuterEdge(_ edge: Edge, of screen: CGRect, among others: [CGRect]) -> Bool {
        !others.contains { frame in
            guard frame.maxY > screen.minY, frame.minY < screen.maxY else { return false }
            return switch edge {
            case .left: abs(frame.maxX - screen.minX) <= 2
            case .right: abs(frame.minX - screen.maxX) <= 2
            }
        }
    }

    /// Centered on `point.y` and clamped inside `visibleFrame`, with `padding`
    /// above and below. The window extends `bezelOverhang` past the physical
    /// screen edge; the on-screen span stays `size` wide so the notch remains
    /// on the bezel. The shelf never widens or narrows to dodge the menu bar
    /// or Dock; only its Y changes.
    static func panelFrame(for point: CGPoint, in visibleFrame: CGRect,
                           edge: Edge, size: CGSize, screenFrame: CGRect? = nil) -> CGRect {
        let height = size.height
        let screen = screenFrame ?? visibleFrame
        let width = size.width + bezelOverhang
        let x = edge == .left ? screen.minX - bezelOverhang : screen.maxX - size.width
        let lowest = visibleFrame.minY + padding
        let highest = visibleFrame.maxY - height - padding
        let preferred = point.y - height / 2
        let y = highest < lowest ? lowest : min(max(preferred, lowest), highest)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func expandedFrame(from peek: CGRect, edge: Edge) -> CGRect {
        let width = armedSize.width + bezelOverhang
        let x = edge == .left ? peek.minX : peek.maxX - width
        return CGRect(x: x, y: peek.minY, width: width, height: armedSize.height)
    }
}

#if canImport(AppKit)

@MainActor
private final class EdgeDropShelfPresentation: ObservableObject {
    enum Phase: Equatable { case approaching, armed, taken }

    @Published var phase: Phase = .approaching
    @Published var target = ""
    @Published var fileLabel = ""
    @Published var edge: EdgeDropGeometry.Edge = .right
    @Published var retracting = false
    @Published var reduceMotion = false
}

/// Bezel-hugging vertical notch-ear silhouette: concave quarter-circle fillets
/// where it meets the screen edge, straight horizontal shoulders, and rounded
/// convex inner corners around a clean vertical inner face.
private struct EdgeGloopShape: InsettableShape {
    let edge: EdgeDropGeometry.Edge
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> EdgeGloopShape {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    static func cgPath(in rect: CGRect, edge: EdgeDropGeometry.Edge, inset: CGFloat = 0) -> CGPath {
        let r = rect.insetBy(dx: inset, dy: inset)
        guard r.width > 8, r.height > 16 else { return CGPath(rect: r, transform: nil) }
        let f = min(18, r.height * 0.16, r.width * 0.36)
        let bodyHeight = r.height - 2 * f
        let c = min(18, bodyHeight * 0.45, max(4, r.width - f - 2))
        let topY = r.minY
        let botY = r.maxY
        let path = CGMutablePath()

        if edge == .right {
            let xEdge = r.maxX
            let xInner = r.minX
            path.move(to: CGPoint(x: xEdge, y: topY))
            path.addQuadCurve(to: CGPoint(x: xEdge - f, y: topY + f),
                              control: CGPoint(x: xEdge, y: topY + f))
            path.addLine(to: CGPoint(x: xInner + c, y: topY + f))
            path.addQuadCurve(to: CGPoint(x: xInner, y: topY + f + c),
                              control: CGPoint(x: xInner, y: topY + f))
            path.addLine(to: CGPoint(x: xInner, y: botY - f - c))
            path.addQuadCurve(to: CGPoint(x: xInner + c, y: botY - f),
                              control: CGPoint(x: xInner, y: botY - f))
            path.addLine(to: CGPoint(x: xEdge - f, y: botY - f))
            path.addQuadCurve(to: CGPoint(x: xEdge, y: botY),
                              control: CGPoint(x: xEdge, y: botY - f))
            path.closeSubpath()
        } else {
            let xEdge = r.minX
            let xInner = r.maxX
            path.move(to: CGPoint(x: xEdge, y: topY))
            path.addQuadCurve(to: CGPoint(x: xEdge + f, y: topY + f),
                              control: CGPoint(x: xEdge, y: topY + f))
            path.addLine(to: CGPoint(x: xInner - c, y: topY + f))
            path.addQuadCurve(to: CGPoint(x: xInner, y: topY + f + c),
                              control: CGPoint(x: xInner, y: topY + f))
            path.addLine(to: CGPoint(x: xInner, y: botY - f - c))
            path.addQuadCurve(to: CGPoint(x: xInner - c, y: botY - f),
                              control: CGPoint(x: xInner, y: botY - f))
            path.addLine(to: CGPoint(x: xEdge + f, y: botY - f))
            path.addQuadCurve(to: CGPoint(x: xEdge, y: botY),
                              control: CGPoint(x: xEdge, y: botY - f))
            path.closeSubpath()
        }
        return path
    }

    func path(in rect: CGRect) -> Path {
        Path(Self.cgPath(in: rect, edge: edge, inset: insetAmount))
    }
}

private final class MaskedGloopVisualEffectView: NSVisualEffectView {
    var edge: EdgeDropGeometry.Edge = .right {
        didSet { updateMask() }
    }
    private let maskShape = CAShapeLayer()

    override func layout() {
        super.layout()
        updateMask()
    }

    private func updateMask() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        maskShape.frame = bounds
        maskShape.path = EdgeGloopShape.cgPath(in: bounds, edge: edge)
        layer?.mask = maskShape
    }
}

private struct EdgeDropGlass: NSViewRepresentable {
    let edge: EdgeDropGeometry.Edge

    func makeNSView(context: Context) -> MaskedGloopVisualEffectView {
        let glass = MaskedGloopVisualEffectView()
        glass.material = .hudWindow
        // Behind-window blending frosts the desktop and apps beneath this transparent panel.
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.edge = edge
        return glass
    }

    func updateNSView(_ glass: MaskedGloopVisualEffectView, context: Context) {
        glass.edge = edge
        glass.needsLayout = true
    }
}

@MainActor
private struct EdgeDropShelfCard: View {
    @ObservedObject var state: EdgeDropShelfPresentation
    @Environment(\.colorScheme) private var scheme

    private static let fox = NSImage(named: "FoxRest")
    private var palette: FoxPalette { FoxPalette(scheme: scheme) }
    private var left: Bool { state.edge == .left }
    private var armed: Bool { state.phase == .armed }
    private var taken: Bool { state.phase == .taken }
    private var expanded: Bool { state.phase != .approaching && !state.retracting }
    private var width: CGFloat { expanded ? EdgeDropGeometry.armedSize.width : EdgeDropGeometry.peekSize.width }
    private var anchor: Alignment { left ? .leading : .trailing }
    private var borderward: CGFloat { left ? -1 : 1 }
    private var shellAnimation: Animation? {
        if state.reduceMotion { return nil }
        if state.retracting { return .easeInOut(duration: 0.16) }
        return armed ? .spring(response: EdgeDropGeometry.springResponse,
                               dampingFraction: EdgeDropGeometry.springDamping,
                               blendDuration: 0.12) : nil
    }

    var body: some View {
        let silhouette = EdgeGloopShape(edge: state.edge)
        ZStack(alignment: anchor) {
            tab
                .opacity(expanded ? 0 : 1)
            expandedCard
                .frame(width: EdgeDropGeometry.armedSize.width, height: EdgeDropGeometry.armedSize.height)
                .opacity(expanded ? 1 : 0)
        }
        .frame(width: width, height: EdgeDropGeometry.armedSize.height, alignment: anchor)
        .background {
            ZStack {
                EdgeDropGlass(edge: state.edge)
                silhouette.fill(Color.black.opacity(0.62))
                silhouette.fill(
                    RadialGradient(colors: [
                        (taken ? palette.success : palette.accent).opacity(armed || taken ? 0.30 : 0.08),
                        .clear
                    ], center: left ? .leading : .trailing, startRadius: 6, endRadius: expanded ? 210 : 54)
                )
            }
        }
        .overlay {
            silhouette.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.42), .white.opacity(0.09)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1.25
            )
        }
        .clipShape(silhouette)
        .scaleEffect(x: 1, y: armed ? 1.03 : 1, anchor: left ? .leading : .trailing)
        .opacity(state.retracting ? 0 : 1)
        .animation(shellAnimation, value: expanded)
        .animation(shellAnimation, value: armed)
        // The window overhangs the bezel by 2pt so the outer pixels hit-test.
        // Keep the gloop itself on the bezel; the extra strip is clear.
        .padding(.leading, left ? EdgeDropGeometry.bezelOverhang : 0)
        .padding(.trailing, left ? 0 : EdgeDropGeometry.bezelOverhang)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: anchor)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityTitle)
        .allowsHitTesting(false)
    }

    private var accessibilityTitle: String {
        switch state.phase {
        case .approaching: "Drop files to ferry to \(state.target)"
        case .armed: "Ferry \(state.fileLabel) to \(state.target)"
        case .taken: "Sending \(state.fileLabel) to \(state.target)"
        }
    }

    private var tab: some View {
        HStack(spacing: 3) {
            if left { arrow }
            fox
            if !left { arrow }
        }
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(palette.textSecondary)
        .frame(width: EdgeDropGeometry.peekSize.width,
               height: EdgeDropGeometry.peekSize.height)
    }

    private var expandedCard: some View {
        HStack(spacing: 8) {
            if left { movingArrow }
            VStack(alignment: left ? .trailing : .leading, spacing: 4) {
                ZStack(alignment: left ? .trailing : .leading) {
                    Text("Ferry to \(state.target)")
                        .foregroundStyle(palette.textPrimary)
                        .truncationMode(.middle)
                        .opacity(taken ? 0 : 1)
                    // A local drop has been accepted, not delivered. The receipt
                    // in the menu popover still owns "Delivered" and the fox reaction.
                    Label("Sending", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(palette.success)
                        .shadow(color: palette.success.opacity(0.55), radius: 6)
                        .scaleEffect(taken ? 1 : 0.86, anchor: left ? .trailing : .leading)
                        .opacity(taken ? 1 : 0)
                }
                .font(.system(size: 13.5, weight: .semibold))
                .lineLimit(1)
                .animation(.easeOut(duration: 0.16), value: taken)
                filePill
            }
            .frame(maxWidth: .infinity, alignment: left ? .trailing : .leading)
            if !left { movingArrow }
        }
        .padding(.horizontal, 26)
    }

    private var filePill: some View {
        Label {
            Text(state.fileLabel).lineLimit(1).truncationMode(.middle)
        } icon: {
            Image(systemName: "doc.fill").imageScale(.small)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(palette.textPrimary)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(palette.raisedTop.opacity(0.76), in: Capsule())
        .modifier(BorderwardGlide(taken: taken, x: borderward * 130))
    }

    private var movingArrow: some View {
        arrow
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(taken ? palette.success : palette.accent)
            .shadow(color: taken ? palette.success : palette.accent, radius: 5)
            .modifier(BorderwardGlide(taken: taken, x: borderward * 19))
    }

    private var arrow: Image { Image(systemName: left ? "chevron.left" : "chevron.right") }

    @ViewBuilder private var fox: some View {
        if let sprite = Self.fox {
            Image(nsImage: sprite).resizable().interpolation(.none)
                .frame(width: 22, height: 22)
        } else {
            Image(systemName: "pawprint.fill").foregroundStyle(palette.accent)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 22, height: 22)
        }
    }
}

private struct BorderwardGlide: ViewModifier {
    let taken: Bool
    let x: CGFloat

    func body(content: Content) -> some View {
        content
            .offset(x: taken ? x : 0)
            .opacity(taken ? 0 : 1)
            .animation(.easeIn(duration: 0.22), value: taken)
    }
}

/// The hosting view is decoration. AppKit owns the actual drag destination.
private final class EdgeDropShelfDropView: NSView {
    private let onHighlight: @MainActor (String?) -> Void
    private let onExit: @MainActor () -> Void
    private let onEnd: @MainActor () -> Void
    private let onDrop: @MainActor ([URL]) -> Bool
    private var dragLabel: String?

    init(onHighlight: @escaping @MainActor (String?) -> Void,
         onExit: @escaping @MainActor () -> Void,
         onEnd: @escaping @MainActor () -> Void,
         onDrop: @escaping @MainActor ([URL]) -> Bool) {
        self.onHighlight = onHighlight
        self.onExit = onExit
        self.onEnd = onEnd
        self.onDrop = onDrop
        super.init(frame: NSRect(origin: .zero, size: EdgeDropGeometry.peekSize))
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(onHighlight:onExit:onEnd:onDrop:).") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        let rect = bounds
        // Include the maximum edge. `CGRect.contains` excludes it, which drops
        // the pixel that sits on the outer bezel.
        let inside = local.x >= rect.minX && local.x <= rect.maxX
            && local.y >= rect.minY && local.y <= rect.maxY
        return inside ? self : nil
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dragLabel = nil
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let acceptsCopy = sender.draggingSourceOperationMask.contains(.copy)
        if acceptsCopy, dragLabel == nil {
            let urls = Self.files(in: sender.draggingPasteboard)
            if let first = urls.first {
                dragLabel = urls.count == 1 ? first.lastPathComponent : "\(urls.count) items"
            }
        }
        let label = acceptsCopy ? dragLabel : nil
        onHighlight(label)
        return label == nil ? [] : .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { onExit() }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        dragLabel = nil
        onEnd()
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        sender.draggingSourceOperationMask.contains(.copy) && dragLabel != nil
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard sender.draggingSourceOperationMask.contains(.copy) else { dragLabel = nil; onEnd(); return false }
        let urls = Self.files(in: sender.draggingPasteboard)
        guard !urls.isEmpty else { dragLabel = nil; onEnd(); return false }
        return onDrop(urls)
    }

    private static func files(in board: NSPasteboard) -> [URL] {
        board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
}

private final class EdgeDragMonitor {
    private var tokens: [Any] = []

    func start(onDrag: @escaping @MainActor () -> Void,
               onMouseUp: @escaping @MainActor () -> Void,
               onEscape: @escaping @MainActor () -> Void) {
        stop()
        // Event monitors observe only. If global key monitoring isn't available
        // without Accessibility permission, AppKit's drag-exit still dismisses.
        let drag = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { _ in
            MainActor.assumeIsolated { onDrag() }
        }
        let up = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { _ in
            MainActor.assumeIsolated { onMouseUp() }
        }
        let escape = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { event in
            if event.keyCode == 53 { MainActor.assumeIsolated { onEscape() } }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseUp]) { event in
            if event.type == .leftMouseUp {
                MainActor.assumeIsolated { onMouseUp() }
            } else if event.keyCode == 53 {
                MainActor.assumeIsolated { onEscape() }
            }
            return event
        }
        tokens = [drag, up, escape, local].compactMap { $0 }
    }

    func stop() {
        for token in tokens { NSEvent.removeMonitor(token) }
        tokens.removeAll()
    }

    deinit { stop() }
}

/// Vertical spring with the same response and damping as the armed card.
private struct EdgeDropYSpring {
    private(set) var position: CGFloat = 0
    var target: CGFloat = 0
    private var velocity: CGFloat = 0
    private var lastTime: CFTimeInterval?
    private var started = false

    var settled: Bool { abs(position - target) < 0.35 && abs(velocity) < 6 }

    mutating func reset(to value: CGFloat) {
        position = value
        velocity = 0
        target = value
        lastTime = nil
        started = false
    }

    mutating func settle() {
        position = target
        velocity = 0
        lastTime = nil
        started = false
    }

    /// Keep integrating toward `target`. The first call starts at `origin`.
    mutating func glide(from origin: CGFloat, to target: CGFloat) {
        self.target = target
        if !started {
            position = origin
            velocity = 0
            started = true
        }
    }

    mutating func advance(to time: CFTimeInterval, clamp: ClosedRange<CGFloat>) {
        let elapsed = lastTime.map { min(max(time - $0, 0), 1.0 / 20.0) } ?? (1.0 / 120.0)
        lastTime = time
        var remaining = elapsed
        let slice = 1.0 / 120.0
        while remaining > 0.000_01 {
            let step = min(slice, remaining)
            integrate(CGFloat(step))
            remaining -= step
        }
        if position < clamp.lowerBound {
            position = clamp.lowerBound
            if velocity < 0 { velocity = 0 }
        } else if position > clamp.upperBound {
            position = clamp.upperBound
            if velocity > 0 { velocity = 0 }
        }
        if settled {
            position = min(max(target, clamp.lowerBound), clamp.upperBound)
            velocity = 0
        }
    }

    private mutating func integrate(_ dt: CGFloat) {
        let response = CGFloat(EdgeDropGeometry.springResponse)
        let dampingFraction = CGFloat(EdgeDropGeometry.springDamping)
        let omega = 2 * CGFloat.pi / response
        let stiffness = omega * omega
        let damping = 2 * dampingFraction * omega
        let acceleration = -stiffness * (position - target) - damping * velocity
        velocity += acceleration * dt
        position += velocity * dt
    }
}

/// A nonactivating drop destination on the configured external edge.
/// The notch glides vertically with the pointer and expands across the approach band.
@MainActor
final class EdgeDropShelfController {
    var activeEdge: EdgeDropGeometry.Edge? {
        didSet { if activeEdge != oldValue { hide() } }
    }

    private let onDrop: @MainActor ([URL]) -> Bool
    private let targetName: @MainActor () -> String
    private let monitor = EdgeDragMonitor()
    private let state = EdgeDropShelfPresentation()
    private var panel: NSPanel?
    private var mouseUpCleanup: Task<Void, Never>?
    private var dropAnimation: Task<Void, Never>?
    private var spring = EdgeDropYSpring()
    private var springFrame: CGRect?
    private var yClamp: ClosedRange<CGFloat> = 0...0
    private var springTimer: Timer?
    private var latestDragURLs: [URL] = []
    private var releaseQueued = false

    init(onDrop: @escaping @MainActor ([URL]) -> Bool,
         targetName: @escaping @MainActor () -> String) {
        self.onDrop = onDrop
        self.targetName = targetName
        monitor.start(
            onDrag: { [weak self] in self?.pointerMoved() },
            onMouseUp: { [weak self] in self?.mouseReleased() },
            onEscape: { [weak self] in self?.hide() }
        )
    }

    func stop() {
        monitor.stop()
        hide()
        panel?.contentView = nil
        panel = nil
    }

    private func pointerMoved() {
        guard state.phase != .taken, let edge = activeEdge else { return }
        let point = NSEvent.mouseLocation
        let screens = NSScreen.screens
        guard let screen = screenContaining(point, among: screens),
              EdgeDropGeometry.isOuterEdge(edge, of: screen.frame,
                                           among: screens.filter { $0 !== screen }.map(\.frame)) else {
            hide()
            return
        }
        if Self.dragPasteboardHasFiles {
            if latestDragURLs.isEmpty {
                latestDragURLs = Self.fileURLs(NSPasteboard(name: .drag))
            }
        }
        let near = Self.dragPasteboardHasFiles
            && EdgeDropGeometry.shouldArm(point, edge: edge, screen: screen.frame)
        // Being over the card must not freeze Y. It only refuses to dismiss.
        let onArmedCard = state.phase == .armed && panel?.isVisible == true
            && pointerIsOnArmedCard(point, screen: screen, edge: edge)
        guard near || onArmedCard else {
            hide()
            return
        }
        show(on: screen, edge: edge, at: point)
    }

    private func show(on screen: NSScreen, edge: EdgeDropGeometry.Edge, at point: CGPoint) {
        let panel = self.panel ?? makePanel()
        let appearing = !panel.isVisible
        if state.edge != edge { state.edge = edge }
        let name = targetName()
        if state.target != name { state.target = name }
        if state.retracting { state.retracting = false }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if state.reduceMotion != reduce { state.reduceMotion = reduce }
        // Arm the hit window immediately so a pointer in the approach band is inside it.
        let frame = EdgeDropGeometry.panelFrame(for: point, in: screen.visibleFrame,
                                                edge: edge, size: EdgeDropGeometry.armedSize,
                                                screenFrame: screen.frame)
        raiseAboveDock(panel)
        place(panel, frame: frame, visible: screen.visibleFrame, glide: !appearing && !reduce)
        if appearing { panel.orderFrontRegardless() }
        // Ordering a floating panel can put it back under the Dock.
        raiseAboveDock(panel)
        guard state.phase == .approaching else { return }
        if state.fileLabel.isEmpty, let summary = Self.summary(of: latestDragURLs) {
            state.fileLabel = summary
        }
        state.phase = .armed
    }

    private func makePanel() -> NSPanel {
        let view = EdgeDropShelfDropView(
            onHighlight: { [weak self] label in self?.highlight(label) },
            onExit: { [weak self] in self?.dragExited() },
            onEnd: { [weak self] in self?.resolveRelease() },
            onDrop: { [weak self] urls in self?.drop(urls) ?? false }
        )
        let hosting = NSHostingView(rootView: EdgeDropShelfCard(state: state))
        hosting.sizingOptions = []
        hosting.frame = view.bounds
        hosting.autoresizingMask = [.width, .height]
        view.addSubview(hosting)
        let panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isMovable = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = view
        raiseAboveDock(panel)
        self.panel = panel
        return panel
    }

    private func raiseAboveDock(_ panel: NSPanel) {
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 1)
    }

    private func highlight(_ label: String?) {
        guard panel?.isVisible == true, state.phase != .taken else { return }
        guard let label else {
            // A drag update can arrive before the file list. The approach band still owns the drop.
            if pointerKeepsShelf(NSEvent.mouseLocation) { return }
            hide()
            return
        }
        if state.fileLabel != label { state.fileLabel = label }
        // The window is already the armed size. The glass springs into it.
        if state.phase == .approaching { state.phase = .armed }
    }

    private func drop(_ urls: [URL]) -> Bool {
        guard state.phase == .armed, activeEdge == state.edge, panel?.isVisible == true,
              onDrop(urls) else { hide(); return false }
        mouseUpCleanup?.cancel()
        mouseUpCleanup = nil
        releaseQueued = false
        guard let panel, panel.isVisible, activeEdge != nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            hide()
            return true
        }
        state.phase = .taken
        panel.ignoresMouseEvents = true
        dropAnimation = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self else { return }
            self.state.retracting = true
            try? await Task.sleep(for: .milliseconds(140))
            if !Task.isCancelled { self.hide() }
        }
        return true
    }

    private func mouseReleased() {
        resolveRelease()
    }

    /// AppKit only delivers a drop when the pointer is on the window. A release
    /// still in the approach band, while the notch is gliding, has to land too.
    private func resolveRelease() {
        guard let panel, panel.isVisible, state.phase != .taken, !releaseQueued else { return }
        let point = NSEvent.mouseLocation
        let onWindow = Self.closed(panel.frame, contains: point)
        if !onWindow, pointerKeepsShelf(point) {
            let urls = Self.fileURLs(NSPasteboard(name: .drag))
            let resolved = urls.isEmpty ? latestDragURLs : urls
            if !resolved.isEmpty, drop(resolved) { return }
        }
        releaseQueued = true
        mouseUpCleanup?.cancel()
        // The global observer can see the mouse-up before AppKit performs the drop.
        mouseUpCleanup = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self, !Task.isCancelled, self.state.phase != .taken else { return }
            // AppKit did not take the drop. Accept it if the pointer is still on the edge.
            let point = NSEvent.mouseLocation
            if self.pointerKeepsShelf(point) {
                let urls = Self.fileURLs(NSPasteboard(name: .drag))
                let resolved = urls.isEmpty ? self.latestDragURLs : urls
                if !resolved.isEmpty, self.drop(resolved) { return }
            }
            self.hide()
        }
    }

    private func dragExited() {
        guard state.phase != .taken else { return }
        if pointerKeepsShelf(NSEvent.mouseLocation) { return }
        hide()
    }

    private func hide() {
        stopSpring()
        spring.reset(to: 0)
        springFrame = nil
        mouseUpCleanup?.cancel()
        mouseUpCleanup = nil
        releaseQueued = false
        latestDragURLs = []
        dropAnimation?.cancel()
        dropAnimation = nil
        guard let panel, panel.isVisible || state.phase != .approaching else { return }
        panel.orderOut(nil)
        panel.ignoresMouseEvents = false
        state.phase = .approaching
        state.retracting = false
        state.fileLabel = ""
    }

    private func place(_ panel: NSPanel, frame: CGRect, visible: CGRect, glide: Bool) {
        let low = visible.minY + EdgeDropGeometry.padding
        let high = max(low, visible.maxY - frame.height - EdgeDropGeometry.padding)
        yClamp = low...high
        var target = frame
        target.origin.y = min(max(frame.minY, low), high)
        springFrame = target
        if !glide {
            stopSpring()
            spring.reset(to: target.minY)
            panel.setFrame(target, display: panel.isVisible)
            return
        }
        spring.glide(from: min(max(panel.frame.minY, low), high), to: target.minY)
        spring.advance(to: CACurrentMediaTime(), clamp: yClamp)
        var current = target
        current.origin.y = min(max(spring.position, low), high)
        panel.setFrame(current, display: true)
        if spring.settled {
            stopSpring()
            spring.settle()
            panel.setFrame(target, display: true)
        } else {
            startSpring()
        }
    }

    private func startSpring() {
        guard springTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickSpring() }
        }
        timer.tolerance = 1.0 / 240.0
        springTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopSpring() {
        springTimer?.invalidate()
        springTimer = nil
    }

    private func tickSpring() {
        guard let panel, panel.isVisible, var frame = springFrame else {
            stopSpring()
            return
        }
        spring.advance(to: CACurrentMediaTime(), clamp: yClamp)
        frame.origin.y = spring.position
        panel.setFrame(frame, display: true)
        if spring.settled {
            frame.origin.y = min(max(spring.target, yClamp.lowerBound), yClamp.upperBound)
            panel.setFrame(frame, display: true)
            spring.settle()
            stopSpring()
        }
    }

    private func screenContaining(_ point: CGPoint, among screens: [NSScreen]) -> NSScreen? {
        if let hit = screens.first(where: { $0.frame.contains(point) }) {
            return hit
        }
        return screens.first { screen in
            let frame = screen.frame
            if point.x >= frame.minX, point.x <= frame.maxX,
               point.y >= frame.minY, point.y <= frame.maxY {
                return true
            }
            let withinY = point.y >= frame.minY && point.y <= frame.maxY
            let outside = point.x < frame.minX ? frame.minX - point.x : point.x - frame.maxX
            return withinY && outside >= 0 && outside <= EdgeDropGeometry.bezelOverhang
        }
    }

    private func pointerKeepsShelf(_ point: CGPoint) -> Bool {
        guard let edge = activeEdge else { return false }
        let screens = NSScreen.screens
        guard let screen = screenContaining(point, among: screens),
              EdgeDropGeometry.isOuterEdge(edge, of: screen.frame,
                                           among: screens.filter { $0 !== screen }.map(\.frame)) else { return false }
        if EdgeDropGeometry.shouldArm(point, edge: edge, screen: screen.frame) { return true }
        guard state.phase == .armed, panel?.isVisible == true else { return false }
        return pointerIsOnArmedCard(point, screen: screen, edge: edge)
    }

    /// The armed card follows the pointer, so its column — not the lagging frame
    /// alone — is what counts as still on the shelf.
    private func pointerIsOnArmedCard(_ point: CGPoint, screen: NSScreen,
                                     edge: EdgeDropGeometry.Edge) -> Bool {
        if let panel, Self.closed(panel.frame, contains: point) { return true }
        let target = EdgeDropGeometry.panelFrame(for: point, in: screen.visibleFrame,
                                                 edge: edge, size: EdgeDropGeometry.armedSize,
                                                 screenFrame: screen.frame)
        return Self.closed(target, contains: point)
    }

    private static func closed(_ rect: CGRect, contains point: CGPoint) -> Bool {
        point.x >= rect.minX && point.x <= rect.maxX && point.y >= rect.minY && point.y <= rect.maxY
    }

    private static var dragPasteboardHasFiles: Bool {
        NSPasteboard(name: .drag).canReadObject(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ])
    }

    private static func fileURLs(_ board: NSPasteboard) -> [URL] {
        board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private static func summary(of urls: [URL]) -> String? {
        guard let first = urls.first else { return nil }
        return urls.count == 1 ? first.lastPathComponent : "\(urls.count) items"
    }
}

#endif
