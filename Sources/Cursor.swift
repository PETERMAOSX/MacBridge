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
    static func exitScreen(at point: CGPoint, dx: Double, dy: Double, edge: PeerEdge, screens: [CGRect]) -> CGRect? {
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

// The window server only enlarges the pointer for shakes from physical hardware.
// Shakes that arrive from the other Mac are detected here, about as strictly as
// the system does: four fast reversals along one axis within 0.8 s. Each stroke
// must cover 60 points at 1500 points per second or more, so ordinary back and
// forth positioning never counts.
struct ShakeDetector {
    private var run = [Double](repeating: 0, count: 2)
    private var began = [Double](repeating: 0, count: 2)
    private var reversals = [Double]()
    mutating func feed(dx: Double, dy: Double, time: Double) -> Bool {
        for (axis, d) in [dx, dy].enumerated() where d != 0 {
            // Only motion mostly along this axis belongs to a stroke on it.
            let other = axis == 0 ? dy : dx
            guard abs(d) >= abs(other) else { continue }
            if run[axis] != 0 && (run[axis] > 0) != (d > 0) {
                let length = abs(run[axis])
                let speed = length / max(time - began[axis], 0.001)
                if length >= 60 && speed >= 1500 { reversals.append(time) } else { reversals.removeAll() }
                run[axis] = 0
            }
            if run[axis] == 0 { began[axis] = time }
            run[axis] += d
        }
        reversals.removeAll { time - $0 > 0.8 }
        return reversals.count >= 4
    }
}

final class ShakeLocator {
    private typealias Connection = @convention(c) () -> Int32
    private typealias SetScale = @convention(c) (Int32, Float) -> Int32
    private typealias GetScale = @convention(c) (Int32, UnsafeMutablePointer<Float>) -> Int32
    private static let api: (Int32, SetScale, GetScale)? = {
        guard let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW),
            let c = dlsym(sky, "CGSMainConnectionID"), let s = dlsym(sky, "CGSSetCursorScale"),
            let g = dlsym(sky, "CGSGetCursorScale")
        else { return nil }
        return (
            unsafeBitCast(c, to: Connection.self)(), unsafeBitCast(s, to: SetScale.self),
            unsafeBitCast(g, to: GetScale.self)
        )
    }()
    private var detector = ShakeDetector()
    private var base: Float?
    private var scale: Float = 1
    private var shakingUntil = 0.0
    private var timer: Timer?
    private(set) var enlarged = false

    func feed(dx: Double, dy: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        guard detector.feed(dx: dx, dy: dy, time: now) else { return }
        guard base != nil || begin() else { return }
        shakingUntil = now + 0.25
    }
    private func begin() -> Bool {
        let off = CFPreferencesCopyAppValue(
            "CGDisableCursorLocationMagnification" as CFString, "com.apple.universalaccess" as CFString) as? Bool
        guard off != true else { return false }
        #if TESTING
            base = 1
        #else
            guard let api = Self.api else { return false }
            var current: Float = 1
            guard api.2(api.0, &current) == 0, current > 0 else { return false }
            base = current
        #endif
        scale = base!
        enlarged = true
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] _ in self?.step() }
        return true
    }
    private func step() {
        guard let base else { return }
        let shaking = ProcessInfo.processInfo.systemUptime < shakingUntil
        let target = shaking ? min(base * 4, 8) : base
        scale += (target - scale) * (shaking ? 0.2 : 0.25)
        if !shaking && abs(scale - base) < 0.02 {
            reset()
            return
        }
        apply(scale)
    }
    private func apply(_ value: Float) {
        #if !TESTING
            if let api = Self.api { _ = api.1(api.0, value) }
        #endif
    }
    // Restores the user's pointer size immediately.
    func reset() {
        timer?.invalidate()
        timer = nil
        if let base { apply(base) }
        base = nil
        enlarged = false
    }
}
