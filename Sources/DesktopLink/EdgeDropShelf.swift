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

    static let peekSize = CGSize(width: 68, height: 112)
    static let armedSize = CGSize(width: 292, height: 112)
    static let approachDistance: CGFloat = 104

    /// Space kept between the shelf and the top and bottom of the usable screen.
    static let padding: CGFloat = 12

    /// True when `point` (a global screen point) sits inside `screenFrame` and
    /// within `threshold` of the chosen edge. A negative threshold never matches.
    static func isNearEdge(_ point: CGPoint, in screenFrame: CGRect,
                           edge: Edge, threshold: CGFloat = 28) -> Bool {
        guard threshold >= 0,
              point.x >= screenFrame.minX, point.x <= screenFrame.maxX,
              point.y >= screenFrame.minY, point.y <= screenFrame.maxY else { return false }
        switch edge {
        case .left:
            return point.x - screenFrame.minX <= threshold
        case .right:
            return screenFrame.maxX - point.x <= threshold
        }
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

    /// A frame flush with `edge`, centered on `point.y` and kept inside
    /// `visibleFrame` with `padding` at the top and bottom. The shelf never
    /// widens or narrows to dodge the menu bar or Dock; only its Y changes.
    static func panelFrame(for point: CGPoint, in visibleFrame: CGRect,
                           edge: Edge, size: CGSize, screenFrame: CGRect? = nil) -> CGRect {
        let width = size.width
        let height = size.height
        let screen = screenFrame ?? visibleFrame
        let x = edge == .left ? screen.minX : screen.maxX - width
        let lowest = visibleFrame.minY + padding
        let highest = visibleFrame.maxY - height - padding
        let preferred = point.y - height / 2
        let y = highest < lowest ? lowest : min(max(preferred, lowest), highest)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func expandedFrame(from peek: CGRect, edge: Edge) -> CGRect {
        let x = edge == .left ? peek.minX : peek.maxX - armedSize.width
        return CGRect(origin: CGPoint(x: x, y: peek.minY), size: armedSize)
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

/// Organic bezel-hugging liquid gloop silhouette with concave surface-tension
/// flares at the top and bottom where it emerges from the screen edge.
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
        guard r.width > 4, r.height > 8 else { return CGPath(rect: r, transform: nil) }
        let flare = min(20, r.height * 0.22)
        let bulge = min(30, r.width * 0.44)
        let path = CGMutablePath()

        if edge == .right {
            // Flush along maxX (screen right edge), swelling smoothly to minX.
            let xEdge = r.maxX
            let xInner = r.minX
            let topY = r.minY
            let botY = r.maxY
            let midY = r.midY

            path.move(to: CGPoint(x: xEdge, y: topY))
            // Top concave meniscus pulling smoothly out from the screen edge.
            path.addCurve(
                to: CGPoint(x: xInner + bulge, y: topY + flare),
                control1: CGPoint(x: xEdge - bulge * 0.25, y: topY + flare * 0.92),
                control2: CGPoint(x: xInner + bulge * 1.45, y: topY + flare * 0.96)
            )
            // Plump rounded liquid dome on the inner (left) side.
            path.addCurve(
                to: CGPoint(x: xInner, y: midY),
                control1: CGPoint(x: xInner + bulge * 0.28, y: topY + flare * 1.08),
                control2: CGPoint(x: xInner, y: midY - r.height * 0.24)
            )
            path.addCurve(
                to: CGPoint(x: xInner + bulge, y: botY - flare),
                control1: CGPoint(x: xInner, y: midY + r.height * 0.24),
                control2: CGPoint(x: xInner + bulge * 0.28, y: botY - flare * 1.08)
            )
            // Bottom concave meniscus merging seamlessly back into the screen edge.
            path.addCurve(
                to: CGPoint(x: xEdge, y: botY),
                control1: CGPoint(x: xInner + bulge * 1.45, y: botY - flare * 0.96),
                control2: CGPoint(x: xEdge - bulge * 0.25, y: botY - flare * 0.92)
            )
            path.closeSubpath()
        } else {
            // Flush along minX (screen left edge), swelling smoothly to maxX.
            let xEdge = r.minX
            let xInner = r.maxX
            let topY = r.minY
            let botY = r.maxY
            let midY = r.midY

            path.move(to: CGPoint(x: xEdge, y: topY))
            path.addCurve(
                to: CGPoint(x: xInner - bulge, y: topY + flare),
                control1: CGPoint(x: xEdge + bulge * 0.25, y: topY + flare * 0.92),
                control2: CGPoint(x: xInner - bulge * 1.45, y: topY + flare * 0.96)
            )
            path.addCurve(
                to: CGPoint(x: xInner, y: midY),
                control1: CGPoint(x: xInner - bulge * 0.28, y: topY + flare * 1.08),
                control2: CGPoint(x: xInner, y: midY - r.height * 0.24)
            )
            path.addCurve(
                to: CGPoint(x: xInner - bulge, y: botY - flare),
                control1: CGPoint(x: xInner, y: midY + r.height * 0.24),
                control2: CGPoint(x: xInner - bulge * 0.28, y: botY - flare * 1.08)
            )
            path.addCurve(
                to: CGPoint(x: xEdge, y: botY),
                control1: CGPoint(x: xInner - bulge * 1.45, y: botY - flare * 0.96),
                control2: CGPoint(x: xEdge + bulge * 0.25, y: botY - flare * 0.92)
            )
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
        return armed ? .spring(response: 0.34, dampingFraction: 0.66, blendDuration: 0.12) : nil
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
                silhouette.fill(
                    RadialGradient(colors: [
                        (taken ? palette.success : palette.accent).opacity(armed || taken ? 0.34 : 0.12),
                        .clear
                    ], center: left ? .leading : .trailing, startRadius: 8, endRadius: expanded ? 220 : 62)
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
    private let onDrop: @MainActor ([URL]) -> Bool
    private var dragLabel: String?

    init(onHighlight: @escaping @MainActor (String?) -> Void,
         onExit: @escaping @MainActor () -> Void,
         onDrop: @escaping @MainActor ([URL]) -> Bool) {
        self.onHighlight = onHighlight
        self.onExit = onExit
        self.onDrop = onDrop
        super.init(frame: NSRect(origin: .zero, size: EdgeDropGeometry.peekSize))
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(onHighlight:onExit:onDrop:).") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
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

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { finishDrag() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { finishDrag() }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        sender.draggingSourceOperationMask.contains(.copy) && dragLabel != nil
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard sender.draggingSourceOperationMask.contains(.copy) else { finishDrag(); return false }
        let urls = Self.files(in: sender.draggingPasteboard)
        guard !urls.isEmpty else { finishDrag(); return false }
        return onDrop(urls)
    }

    private func finishDrag() {
        dragLabel = nil
        onExit()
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

/// A nonactivating drop destination on the configured external edge. It stays
/// anchored while armed and becomes click-through as soon as it takes the drop.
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
        guard let screen = screens.first(where: { $0.frame.contains(point) })
                ?? screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(point) }),
              EdgeDropGeometry.isOuterEdge(edge, of: screen.frame,
                                           among: screens.filter { $0 !== screen }.map(\.frame)) else {
            hide()
            return
        }
        // Keep the sticky blob anchored with a generous magnetic retention margin while armed.
        if let panel, panel.isVisible {
            let retention = state.phase == .armed ? panel.frame.insetBy(dx: -24, dy: -20) : panel.frame
            if retention.contains(point) { return }
        }
        guard EdgeDropGeometry.isNearEdge(point, in: screen.frame, edge: edge,
                                          threshold: EdgeDropGeometry.approachDistance),
              NSPasteboard(name: .drag).canReadObject(forClasses: [NSURL.self],
                                                     options: [.urlReadingFileURLsOnly: true]) else {
            hide()
            return
        }
        show(on: screen, edge: edge, at: point)
    }

    private func show(on screen: NSScreen, edge: EdgeDropGeometry.Edge, at point: CGPoint) {
        let panel = self.panel ?? makePanel()
        guard state.phase != .armed || !panel.isVisible else { return }
        state.edge = edge
        state.phase = .approaching
        state.target = targetName()
        state.retracting = false
        state.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let frame = EdgeDropGeometry.panelFrame(for: point, in: screen.visibleFrame,
                                                edge: edge, size: EdgeDropGeometry.peekSize,
                                                screenFrame: screen.frame)
        panel.setFrame(frame, display: panel.isVisible)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func makePanel() -> NSPanel {
        let view = EdgeDropShelfDropView(
            onHighlight: { [weak self] label in self?.highlight(label) },
            onExit: { [weak self] in self?.dragExited() },
            onDrop: { [weak self] urls in self?.drop(urls) ?? false }
        )
        let hosting = NSHostingView(rootView: EdgeDropShelfCard(state: state))
        hosting.sizingOptions = []
        hosting.frame = view.bounds
        hosting.autoresizingMask = [.width, .height]
        view.addSubview(hosting)
        let panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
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
        self.panel = panel
        return panel
    }

    private func highlight(_ label: String?) {
        guard let panel, panel.isVisible, state.phase != .taken else { return }
        guard let label else { hide(); return }
        if state.fileLabel != label { state.fileLabel = label }
        guard state.phase == .approaching else { return }
        // Grow the hit area up front. The glass and the content spring into it.
        panel.setFrame(EdgeDropGeometry.expandedFrame(from: panel.frame, edge: state.edge), display: true)
        state.phase = .armed
    }

    private func drop(_ urls: [URL]) -> Bool {
        guard state.phase == .armed, activeEdge == state.edge, panel?.isVisible == true,
              onDrop(urls) else { hide(); return false }
        mouseUpCleanup?.cancel()
        mouseUpCleanup = nil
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
        guard panel?.isVisible == true, state.phase != .taken else { return }
        mouseUpCleanup?.cancel()
        // The global observer can see the mouse-up before AppKit performs the drop.
        mouseUpCleanup = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            if !Task.isCancelled { self?.dragExited() }
        }
    }

    private func dragExited() {
        if state.phase != .taken { hide() }
    }

    private func hide() {
        mouseUpCleanup?.cancel()
        mouseUpCleanup = nil
        dropAnimation?.cancel()
        dropAnimation = nil
        guard let panel, panel.isVisible || state.phase != .approaching else { return }
        panel.orderOut(nil)
        panel.ignoresMouseEvents = false
        state.phase = .approaching
        state.retracting = false
        state.fileLabel = ""
    }
}

#endif
