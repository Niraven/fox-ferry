import Foundation

#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
struct EdgeDropShelfChecks {
    static func main() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let center = CGPoint(x: screen.midX, y: screen.midY)

        // Left and right edges, with the opposite edge refusing the same point.
        let leftEdge = CGPoint(x: screen.minX + 6, y: 420)
        precondition(EdgeDropGeometry.isNearEdge(leftEdge, in: screen, edge: .left))
        precondition(!EdgeDropGeometry.isNearEdge(leftEdge, in: screen, edge: .right))
        let rightEdge = CGPoint(x: screen.maxX - 6, y: 420)
        precondition(EdgeDropGeometry.isNearEdge(rightEdge, in: screen, edge: .right))
        precondition(!EdgeDropGeometry.isNearEdge(rightEdge, in: screen, edge: .left))

        // The middle of the display is never a drop edge.
        precondition(!EdgeDropGeometry.isNearEdge(center, in: screen, edge: .left))
        precondition(!EdgeDropGeometry.isNearEdge(center, in: screen, edge: .right))

        // Points outside the display frame never match, however close in X.
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: -120, y: 420), in: screen, edge: .left))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: screen.maxX + 120, y: 420), in: screen, edge: .right))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: 6, y: screen.maxY + 40), in: screen, edge: .left))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: 1434, y: screen.minY - 40), in: screen, edge: .right))

        // Up to 2pt outside the outer edge still counts. Farther out misses,
        // and the slop does not bleed onto the opposite edge or past the vertical span.
        precondition(EdgeDropGeometry.isNearEdge(CGPoint(x: screen.minX - 2, y: 420), in: screen, edge: .left))
        precondition(EdgeDropGeometry.isNearEdge(CGPoint(x: screen.maxX + 2, y: 420), in: screen, edge: .right))
        precondition(EdgeDropGeometry.isNearEdge(CGPoint(x: screen.maxX + 1, y: 420), in: screen, edge: .right, threshold: 0))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: screen.minX - 3, y: 420), in: screen, edge: .left))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: screen.maxX + 3, y: 420), in: screen, edge: .right, threshold: 400))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: screen.maxX + 2, y: 420), in: screen, edge: .left))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: screen.minX - 2, y: 420), in: screen, edge: .right))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: screen.minX - 2, y: screen.maxY + 1), in: screen, edge: .left))
        precondition(!EdgeDropGeometry.shouldArm(center, edge: .left, screen: screen))
        precondition(!EdgeDropGeometry.shouldArm(center, edge: .right, screen: screen))

        // The threshold is honoured and a negative threshold never matches.
        precondition(EdgeDropGeometry.isNearEdge(CGPoint(x: 24, y: 420), in: screen, edge: .left, threshold: 28))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: 60, y: 420), in: screen, edge: .left, threshold: 28))
        precondition(EdgeDropGeometry.isNearEdge(CGPoint(x: 60, y: 420), in: screen, edge: .left, threshold: 64))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: 0, y: 420), in: screen, edge: .left, threshold: -10))

        // A display that starts away from the main screen's origin.
        let external = CGRect(x: 1440, y: 120, width: 1920, height: 1080)
        precondition(EdgeDropGeometry.isNearEdge(CGPoint(x: external.minX + 10, y: 400), in: external, edge: .left))
        precondition(EdgeDropGeometry.isNearEdge(CGPoint(x: external.maxX - 10, y: 400), in: external, edge: .right))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: external.minX + 10, y: 400), in: external, edge: .right))
        precondition(!EdgeDropGeometry.isOuterEdge(.right, of: screen, among: [external]))
        precondition(!EdgeDropGeometry.isOuterEdge(.left, of: external, among: [screen]))
        precondition(EdgeDropGeometry.isOuterEdge(.left, of: screen, among: [external]))
        precondition(EdgeDropGeometry.isOuterEdge(.right, of: screen, among: [external.offsetBy(dx: 100, dy: 0)]))
        precondition(EdgeDropGeometry.isOuterEdge(.right, of: screen, among: [external.offsetBy(dx: 0, dy: 900)]))

        // The shelf sits under the menu bar, so the usable frame is shorter.
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = CGSize(width: 240, height: 64)

        let leftPanel = EdgeDropGeometry.panelFrame(for: center, in: visible, edge: .left, size: size)
        precondition(leftPanel.minX == visible.minX - EdgeDropGeometry.bezelOverhang)
        precondition(leftPanel.maxX == visible.minX + size.width)
        precondition(leftPanel.width == size.width + EdgeDropGeometry.bezelOverhang && leftPanel.height == size.height)
        precondition(near(leftPanel.midY, center.y))
        precondition(leftPanel.contains(CGPoint(x: visible.minX, y: leftPanel.midY)))
        precondition(leftPanel.contains(CGPoint(x: visible.minX - 1, y: leftPanel.midY)))

        let rightPanel = EdgeDropGeometry.panelFrame(for: center, in: visible, edge: .right, size: size)
        precondition(rightPanel.maxX == visible.maxX + EdgeDropGeometry.bezelOverhang)
        precondition(rightPanel.minX == visible.maxX - size.width)
        precondition(rightPanel.width == size.width + EdgeDropGeometry.bezelOverhang && rightPanel.height == size.height)
        precondition(rightPanel.contains(CGPoint(x: visible.maxX, y: rightPanel.midY)))
        precondition(rightPanel.contains(CGPoint(x: visible.maxX + 1, y: rightPanel.midY)))

        // Y stays inside the usable frame, with padding, at both extremes.
        let top = EdgeDropGeometry.panelFrame(for: CGPoint(x: 700, y: visible.maxY),
                                              in: visible, edge: .left, size: size)
        precondition(near(top.maxY, visible.maxY - EdgeDropGeometry.padding))
        precondition(top.minY >= visible.minY + EdgeDropGeometry.padding)

        let bottom = EdgeDropGeometry.panelFrame(for: CGPoint(x: 700, y: visible.minY),
                                                 in: visible, edge: .right, size: size)
        precondition(near(bottom.minY, visible.minY + EdgeDropGeometry.padding))
        precondition(bottom.maxY <= visible.maxY - EdgeDropGeometry.padding)

        let above = EdgeDropGeometry.panelFrame(for: CGPoint(x: 700, y: visible.maxY + 400),
                                                in: visible, edge: .left, size: size)
        precondition(near(above.maxY, visible.maxY - EdgeDropGeometry.padding))

        let below = EdgeDropGeometry.panelFrame(for: CGPoint(x: 700, y: visible.minY - 400),
                                                in: visible, edge: .right, size: size)
        precondition(near(below.minY, visible.minY + EdgeDropGeometry.padding))

        // A second display with a negative origin keeps its own flush edge.
        let negative = CGRect(x: -1280, y: -200, width: 1280, height: 1000)
        let negativePanel = EdgeDropGeometry.panelFrame(for: CGPoint(x: -700, y: 300),
                                                        in: negative, edge: .right, size: size)
        precondition(negativePanel.maxX == negative.maxX + EdgeDropGeometry.bezelOverhang)
        precondition(EdgeDropGeometry.isNearEdge(CGPoint(x: negative.minX - 2, y: 300), in: negative, edge: .left))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: negative.minX - 4, y: 300), in: negative, edge: .left))
        precondition(negativePanel.minY >= negative.minY + EdgeDropGeometry.padding)
        precondition(negativePanel.maxY <= negative.maxY - EdgeDropGeometry.padding)

        // The dock's inset only affects Y. The glass stays on the physical screen edge.
        let dockInset = visible.insetBy(dx: 100, dy: 0)
        for edge: EdgeDropGeometry.Edge in [.left, .right] {
            let approachX = edge == .left
                ? screen.minX + EdgeDropGeometry.approachDistance
                : screen.maxX - EdgeDropGeometry.approachDistance
            let point = CGPoint(x: approachX, y: center.y)
            precondition(EdgeDropGeometry.isNearEdge(point, in: screen, edge: edge,
                                                     threshold: EdgeDropGeometry.approachDistance))
            let peek = EdgeDropGeometry.panelFrame(for: point, in: dockInset, edge: edge,
                                                   size: EdgeDropGeometry.peekSize, screenFrame: screen)
            let armed = EdgeDropGeometry.expandedFrame(from: peek, edge: edge)
            precondition(!peek.contains(point)) // Reveals before the cursor enters the dock.
            precondition(armed.contains(point) && armed.contains(peek))
            precondition(EdgeDropGeometry.shouldArm(point, edge: edge, screen: screen))
            precondition(armed.midY == peek.midY)
            let edgePixel = edge == .left ? screen.minX : screen.maxX
            let outsidePixel = edge == .left ? screen.minX - 1 : screen.maxX + 1
            precondition(armed.contains(CGPoint(x: edgePixel, y: armed.midY)))
            precondition(armed.contains(CGPoint(x: outsidePixel, y: armed.midY)))
            if edge == .left {
                precondition(peek.minX == screen.minX - EdgeDropGeometry.bezelOverhang && armed.minX == peek.minX)
                precondition(peek.maxX == screen.minX + EdgeDropGeometry.peekSize.width)
            } else {
                precondition(peek.maxX == screen.maxX + EdgeDropGeometry.bezelOverhang && armed.maxX == peek.maxX)
                precondition(peek.minX == screen.maxX - EdgeDropGeometry.peekSize.width)
            }
        }

        #if os(macOS)
        precondition(FileHandoff.limit == 10_737_418_240)
        precondition(FileHandoff.transferTimeout(for: 0) == 120)
        precondition(FileHandoff.transferTimeout(for: 5 * 1024 * 1024 * 1024) == 2680)
        precondition(FileHandoff.transferTimeout(for: FileHandoff.limit) == 5240)
        #endif

        print("Edge drop approach, seams, sticky expansion, and vertical clamping passed.")
    }

    private static func near(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool {
        abs(lhs - rhs) < 0.001
    }
}
