import CoreGraphics

/// Where the side window goes. Rectangles use AppKit's coordinates (origin bottom left).
enum SidePanelPlacement {
    static let gap: CGFloat = 12

    /// Right of the Simulator window, or left of it when only that side has room. With no room
    /// on either, it stays inside the screen's right edge, overlapping the Simulator.
    static func origin(panel: CGSize, beside simulator: CGRect, in screen: CGRect) -> CGPoint {
        let right = simulator.maxX + gap
        let left = simulator.minX - gap - panel.width
        let x = if right + panel.width <= screen.maxX {
            right
        } else if left >= screen.minX {
            left
        } else {
            screen.maxX - panel.width
        }
        let top = min(simulator.maxY, screen.maxY)
        return CGPoint(x: x, y: max(screen.minY, top - panel.height))
    }

    /// Converts a window-server rectangle (origin top left of the primary screen).
    static func appKitRect(fromWindowServer rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}
