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

        // The threshold is honoured and a negative threshold never matches.
        precondition(EdgeDropGeometry.isNearEdge(CGPoint(x: 24, y: 420), in: screen, edge: .left, threshold: 28))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: 60, y: 420), in: screen, edge: .left, threshold: 28))
        precondition(EdgeDropGeometry.isNearEdge(CGPoint(x: 60, y: 420), in: screen, edge: .left, threshold: 64))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: 6, y: 420), in: screen, edge: .left, threshold: -10))

        // A display that starts away from the main screen's origin.
        let external = CGRect(x: 1440, y: 120, width: 1920, height: 1080)
        precondition(EdgeDropGeometry.isNearEdge(CGPoint(x: external.minX + 10, y: 400), in: external, edge: .left))
        precondition(EdgeDropGeometry.isNearEdge(CGPoint(x: external.maxX - 10, y: 400), in: external, edge: .right))
        precondition(!EdgeDropGeometry.isNearEdge(CGPoint(x: external.minX + 10, y: 400), in: external, edge: .right))

        // The shelf sits under the menu bar, so the usable frame is shorter.
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = CGSize(width: 240, height: 64)

        let leftPanel = EdgeDropGeometry.panelFrame(for: center, in: visible, edge: .left, size: size)
        precondition(leftPanel.minX == visible.minX)
        precondition(leftPanel.width == size.width && leftPanel.height == size.height)
        precondition(near(leftPanel.midY, center.y))

        let rightPanel = EdgeDropGeometry.panelFrame(for: center, in: visible, edge: .right, size: size)
        precondition(rightPanel.maxX == visible.maxX)
        precondition(rightPanel.width == size.width && rightPanel.height == size.height)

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
        precondition(negativePanel.maxX == negative.maxX)
        precondition(negativePanel.minY >= negative.minY + EdgeDropGeometry.padding)
        precondition(negativePanel.maxY <= negative.maxY - EdgeDropGeometry.padding)

        print("Edge drop edge detection, flush anchoring, and vertical clamping passed.")
    }

    private static func near(_ lhs: CGFloat, _ rhs: CGFloat) -> Bool {
        abs(lhs - rhs) < 0.001
    }
}
