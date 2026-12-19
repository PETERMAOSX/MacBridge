import Cocoa

enum Crossing {
    // Quartz may report fractional coordinates or the display's exclusive upper bound.
    // A physical edge shared with another local display is never a MacBridge boundary.
    static func exitScreen(at p: CGPoint, dx: Int, right: Bool, screens: [CGRect]) -> CGRect? {
        guard right ? dx > 0 : dx < 0 else { return nil }
        guard
            let frame = screens.first(where: { $0.contains(p) })
                ?? screens.first(where: { $0.insetBy(dx: -0.5, dy: -0.5).contains(p) })
        else { return nil }
        guard right ? p.x >= frame.maxX - 1.5 : p.x <= frame.minX + 0.5 else { return nil }
        let y = min(frame.maxY - 1, max(frame.minY, p.y))
        let neighbor = CGPoint(x: right ? frame.maxX : frame.minX - 1, y: y)
        return screens.contains(where: { $0.contains(neighbor) }) ? nil : frame
    }

    static func fraction(_ y: CGFloat, in frame: CGRect) -> Double {
        min(1, max(0, (y - frame.minY) / max(1, frame.height - 1)))
    }
    static func landing(left: Bool, fraction: Double, in frame: CGRect) -> CGPoint {
        let inset = min(3, max(0, (frame.width - 1) / 2))
        return CGPoint(
            x: left ? frame.minX + inset : frame.maxX - 1 - inset,
            y: frame.minY + min(1, max(0, fraction)) * max(0, frame.height - 1))
    }
}
