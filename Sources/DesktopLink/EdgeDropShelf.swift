import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
#endif

#if canImport(AppKit)
import AppKit
import SwiftUI
#endif

/// Placement math for the Edge Drop Shelf. Kept free of AppKit so the geometry
/// can be checked without a window server.
enum EdgeDropGeometry {
    enum Edge: Sendable, Equatable {
        case left, right
    }

    /// Space kept between the shelf and the top and bottom of the usable screen.
    static let padding: CGFloat = 12

    /// True when `point` (a global screen point) sits inside `screenFrame` and
    /// within `threshold` of the chosen edge. A negative threshold never matches.
    static func isNearEdge(_ point: CGPoint, in screenFrame: CGRect,
                           edge: Edge, threshold: CGFloat = 28) -> Bool {
        let threshold = max(threshold, 0)
        guard point.x >= screenFrame.minX, point.x <= screenFrame.maxX,
              point.y >= screenFrame.minY, point.y <= screenFrame.maxY else { return false }
        switch edge {
        case .left:
            return point.x - screenFrame.minX <= threshold
        case .right:
            return screenFrame.maxX - point.x <= threshold
        }
    }

    /// A frame flush with `edge`, centered on `point.y` and kept inside
    /// `visibleFrame` with `padding` at the top and bottom. The shelf never
    /// widens or narrows to dodge the menu bar or Dock; only its Y changes.
    static func panelFrame(for point: CGPoint, in visibleFrame: CGRect,
                           edge: Edge, size: CGSize) -> CGRect {
        let width = size.width
        let height = size.height
        let x: CGFloat = edge == .left ? visibleFrame.minX : visibleFrame.maxX - width
        let lowest = visibleFrame.minY + padding
        let highest = visibleFrame.maxY - height - padding
        let preferred = point.y - height / 2
        let y = highest < lowest ? lowest : min(max(preferred, lowest), highest)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

#if canImport(AppKit)

private enum EdgeDropShelfMetrics {
    static let size = CGSize(width: 240, height: 64)
}

/// A compact card that appears only while a file drag is at the configured
/// screen edge, so it can share the corner with the pointer and immediately
/// step aside when the drag ends.
private struct EdgeDropShelfCard: View {
    let target: String
    let highlighted: Bool

    @Environment(\.colorScheme) private var scheme

    private var palette: FoxPalette { FoxPalette(scheme: scheme) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: highlighted ? "arrow.right.circle.fill" : "paperplane.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(palette.onAccent)
                .frame(width: 30, height: 30)
                .background(Circle().fill(palette.accent))
            VStack(alignment: .leading, spacing: 2) {
                Text(highlighted ? "Release to ferry" : "Drop to ferry to \(target)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(highlighted ? target : "Same receipt as Send file…")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11)
        .frame(width: EdgeDropShelfMetrics.size.width,
               height: EdgeDropShelfMetrics.size.height, alignment: .leading)
        .foxCard(radius: 12)
    }
}

/// The drop surface under the card. It owns no window and reports every drag
/// transition so the controller can clear the panel immediately.
private final class EdgeDropShelfDropView: NSView {
    private let onHighlight: @MainActor (Bool) -> Void
    private let onExit: @MainActor () -> Void
    private let onDrop: @MainActor ([URL]) -> Bool

    init(size: CGSize, onHighlight: @escaping @MainActor (Bool) -> Void,
         onExit: @escaping @MainActor () -> Void,
         onDrop: @escaping @MainActor ([URL]) -> Bool) {
        self.onHighlight = onHighlight
        self.onExit = onExit
        self.onDrop = onDrop
        super.init(frame: NSRect(origin: .zero, size: size))
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(size:onHighlight:onExit:onDrop:).") }

    // The SwiftUI card must never swallow the drag or a click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(point) ? self : nil
    }

    override func mouseUp(with event: NSEvent) { onExit() }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepts = readsFiles(sender)
        onHighlight(accepts)
        return accepts ? .copy : []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepts = readsFiles(sender)
        onHighlight(accepts)
        return accepts ? .copy : []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onHighlight(false)
        onExit()
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        onHighlight(false)
        onExit()
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let accepts = readsFiles(sender)
        if !accepts { onHighlight(false) }
        return accepts
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        onHighlight(false)
        onExit()
        guard !urls.isEmpty else { return false }
        return onDrop(urls)
    }

    private func readsFiles(_ sender: any NSDraggingInfo) -> Bool {
        guard sender.draggingSourceOperationMask.contains(.copy) else { return false }
        return sender.draggingPasteboard.canReadObject(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        )
    }
}

/// Owns the two global monitors so their cleanup lives beside their
/// installation and cannot be skipped by a controller teardown order.
private final class EdgeDragMonitor {
    private var tokens: [Any] = []

    func start(onDrag: @escaping @MainActor () -> Void,
               onMouseUp: @escaping @MainActor () -> Void) {
        stop()
        let dragHandler = onDrag
        let upHandler = onMouseUp
        // Mouse-only global monitors need no Accessibility permission and never
        // intercept the event, so normal border crossing keeps working.
        let drag = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { _ in
            MainActor.assumeIsolated { dragHandler() }
        }
        let up = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { _ in
            MainActor.assumeIsolated { upHandler() }
        }
        let esc = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { event in
            if event.keyCode == 53 {
                MainActor.assumeIsolated { upHandler() }
            }
        }
        tokens = [drag, up, esc].compactMap { $0 }
    }

    func stop() {
        for token in tokens { NSEvent.removeMonitor(token) }
        tokens.removeAll()
    }

    deinit { stop() }
}

/// Shows a small drop target only while a file is being dragged along the edge
/// the mouse layout already uses. It is read-only with respect to the drag: the
/// monitors observe, never swallow, and the panel is ordered out on the first
/// mouse-up, drag exit, or drop so it cannot linger over the screen border.
@MainActor
final class EdgeDropShelfController {
    /// The edge the user crosses to reach Linux. `nil` disables the shelf.
    var activeEdge: EdgeDropGeometry.Edge? {
        didSet {
            guard activeEdge == nil, panel?.isVisible == true else { return }
            hide()
        }
    }

    private let onDrop: @MainActor ([URL]) -> Bool
    private let targetName: @MainActor () -> String
    private let monitor = EdgeDragMonitor()
    private var panel: NSPanel?
    private var hosting: NSHostingView<EdgeDropShelfCard>?
    private var highlighted = false

    init(onDrop: @escaping @MainActor ([URL]) -> Bool,
         targetName: @escaping @MainActor () -> String) {
        self.onDrop = onDrop
        self.targetName = targetName
        monitor.start(
            onDrag: { [weak self] in self?.pointerMoved() },
            onMouseUp: { [weak self] in self?.hide() }
        )
    }

    func stop() {
        monitor.stop()
        hide()
        panel?.contentView = nil
        panel = nil
        hosting = nil
    }

    private func pointerMoved() {
        guard let edge = activeEdge else {
            hide()
            return
        }
        let point = NSEvent.mouseLocation
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(point) })
                ?? NSScreen.main else {
            hide()
            return
        }
        // Exclude internal display seams so multi-monitor Mac setups only trigger on the outer desktop edge.
        let isOuterEdge: Bool = switch edge {
        case .left: !screens.contains { $0 !== screen && $0.frame.maxX <= screen.frame.minX + 2 && $0.frame.maxY > screen.frame.minY && $0.frame.minY < screen.frame.maxY }
        case .right: !screens.contains { $0 !== screen && $0.frame.minX >= screen.frame.maxX - 2 && $0.frame.maxY > screen.frame.minY && $0.frame.minY < screen.frame.maxY }
        }
        guard isOuterEdge else {
            hide()
            return
        }
        // While the pointer is on the card itself, keep it still: it is the drop
        // target and must not slide out from under the drag.
        if let panel = panel, panel.isVisible, panel.frame.contains(point) { return }
        guard EdgeDropGeometry.isNearEdge(point, in: screen.frame, edge: edge) else {
            hide()
            return
        }
        let board = NSPasteboard(name: .drag)
        guard board.canReadObject(forClasses: [NSURL.self],
                                  options: [.urlReadingFileURLsOnly: true]) else {
            hide()
            return
        }
        show(on: screen, edge: edge, at: point)
    }

    private func show(on screen: NSScreen, edge: EdgeDropGeometry.Edge, at point: CGPoint) {
        let panel = self.panel ?? makePanel()
        if !panel.isVisible {
            highlighted = false
            hosting?.rootView = EdgeDropShelfCard(target: targetName(), highlighted: false)
        }
        let frame = EdgeDropGeometry.panelFrame(for: point, in: screen.visibleFrame,
                                                edge: edge, size: EdgeDropShelfMetrics.size)
        guard !panel.isVisible else {
            panel.setFrame(frame, display: true)
            return
        }
        panel.setFrame(frame, display: false)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            return
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    private func makePanel() -> NSPanel {
        let view = EdgeDropShelfDropView(
            size: EdgeDropShelfMetrics.size,
            onHighlight: { [weak self] highlighted in self?.setCard(highlighted: highlighted) },
            onExit: { [weak self] in self?.hide() },
            onDrop: { [weak self] urls in self?.drop(urls) ?? false }
        )
        let hosting = NSHostingView(rootView: EdgeDropShelfCard(target: targetName(), highlighted: false))
        hosting.frame = view.bounds
        hosting.autoresizingMask = [.width, .height]
        view.addSubview(hosting)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: EdgeDropShelfMetrics.size),
                            styleMask: [.borderless, .nonactivatingPanel],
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
        self.hosting = hosting
        self.panel = panel
        return panel
    }

    private func setCard(highlighted: Bool) {
        guard self.highlighted != highlighted else { return }
        self.highlighted = highlighted
        hosting?.rootView = EdgeDropShelfCard(target: targetName(), highlighted: highlighted)
    }

    private func drop(_ urls: [URL]) -> Bool {
        hide()
        return onDrop(urls)
    }

    private func hide() {
        guard let panel = panel, panel.isVisible else { return }
        panel.orderOut(nil)
        panel.alphaValue = 1
        highlighted = false
    }
}

#endif
