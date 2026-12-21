import Cocoa

// Signed direction on the wire. Zero is reserved for manual transfers.
enum PeerEdge: Int, CaseIterable {
    case left = -1, right = 1, top = -2, bottom = 2
    var vertical: Bool { abs(rawValue) == 2 }
    var positive: Bool { rawValue > 0 }
    var title: String {
        switch self {
        case .left: return "左侧"
        case .right: return "右侧"
        case .top: return "上侧"
        case .bottom: return "下侧"
        }
    }
    // Transpose Quartz axes for vertical crossings so both paths share edge tolerances.
    func axis(_ p: CGPoint) -> CGPoint { vertical ? CGPoint(x: p.y, y: p.x) : p }
    func axis(_ r: CGRect) -> CGRect {
        vertical ? CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width) : r
    }
    func fraction(_ p: CGPoint, in frame: CGRect) -> Double {
        Crossing.fraction(axis(p).y, in: axis(frame))
    }
    func landing(_ fraction: Double, in frame: CGRect) -> CGPoint {
        axis(Crossing.landing(left: !positive, fraction: fraction, in: axis(frame)))
    }
    func outermost(_ screens: [CGRect]) -> CGRect? {
        screens.min { positive ? axis($0).maxX > axis($1).maxX : axis($0).minX < axis($1).minX }
    }
}

enum Crossing {
    // Quartz may report fractional coordinates or the display's exclusive upper bound.
    // A physical edge shared with another local display is never a MacBridge boundary.
    static func exitScreen(at point: CGPoint, dx: Int, dy: Int, edge: PeerEdge, screens: [CGRect]) -> CGRect? {
        let delta = edge.vertical ? dy : dx
        guard edge.positive ? delta > 0 : delta < 0 else { return nil }
        guard
            let screen = screens.first(where: { $0.contains(point) })
                ?? screens.first(where: { $0.insetBy(dx: -0.5, dy: -0.5).contains(point) })
        else { return nil }
        let p = edge.axis(point), frame = edge.axis(screen)
        guard edge.positive ? p.x >= frame.maxX - 1.5 : p.x <= frame.minX + 0.5 else { return nil }
        let y = min(frame.maxY - 1, max(frame.minY, p.y))
        let neighbor = CGPoint(x: edge.positive ? frame.maxX : frame.minX - 1, y: y)
        return screens.contains(where: { $0.contains(edge.axis(neighbor)) }) ? nil : screen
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
