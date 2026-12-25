import AppKit

/// SimPilot's badge: a phone wearing pilot wings. Drawn in code as a template image, so the
/// menu bar tints it and it stays sharp at any scale.
enum MenuBarIcon {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 26, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            // One wing, then its mirror. Three feathers, longest on top.
            for mirrored in [false, true] {
                func x(_ value: CGFloat) -> CGFloat { mirrored ? 26 - value : value }
                for (tip, y) in [(CGFloat(0.5), CGFloat(11.6)), (2.2, 8.4), (4.2, 5.2)] {
                    let feather = NSBezierPath()
                    feather.move(to: NSPoint(x: x(8.2), y: y - 1.1))
                    feather.line(to: NSPoint(x: x(8.2), y: y + 1.3))
                    feather.curve(
                        to: NSPoint(x: x(tip), y: y + 2),
                        controlPoint1: NSPoint(x: x(6), y: y + 1.3),
                        controlPoint2: NSPoint(x: x(tip + 1.6), y: y + 1.6))
                    feather.curve(
                        to: NSPoint(x: x(8.2), y: y - 1.1),
                        controlPoint1: NSPoint(x: x(tip + 1), y: y - 0.2),
                        controlPoint2: NSPoint(x: x(5.6), y: y - 1.1))
                    feather.fill()
                }
            }
            // The phone: a solid body with the screen and its island cut out.
            let phone = NSBezierPath(roundedRect: NSRect(x: 9, y: 1, width: 8, height: 16), xRadius: 2.4, yRadius: 2.4)
            phone.append(NSBezierPath(roundedRect: NSRect(x: 10.4, y: 2.4, width: 5.2, height: 13.2), xRadius: 1.2, yRadius: 1.2))
            phone.windingRule = .evenOdd
            phone.fill()
            NSBezierPath(roundedRect: NSRect(x: 11.6, y: 13.2, width: 2.8, height: 1.3), xRadius: 0.65, yRadius: 0.65).fill()
            // A paper plane taking off on the screen.
            let plane = NSBezierPath()
            plane.move(to: NSPoint(x: 14.9, y: 11))
            plane.line(to: NSPoint(x: 11, y: 8.6))
            plane.line(to: NSPoint(x: 12.8, y: 8))
            plane.line(to: NSPoint(x: 13.4, y: 6))
            plane.close()
            plane.fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "SimPilot"
        return image
    }()
}
