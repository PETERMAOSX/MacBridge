import Cocoa

enum Swipe: String, Codable { case left, right, up, down }
struct Contacts {
    private var origin: CGPoint?
    private var span: CGFloat?
    private var fired = false
    private var last = 0.0
    mutating func process(_ points: [CGPoint], time: Double, stepZoom: Bool) -> Packet? {
        if time - last > 0.18 || points.count < 2 { self = Contacts() }
        last = time
        if points.count == 3 {
            span = nil
            let center = CGPoint(x: points.map(\.x).reduce(0, +) / 3, y: points.map(\.y).reduce(0, +) / 3)
            guard let origin else {
                self.origin = center
                return nil
            }
            let dx = center.x - origin.x
            let dy = center.y - origin.y
            guard !fired, max(abs(dx), abs(dy)) >= 0.095 else { return nil }
            let direction: Swipe
            if abs(dx) > abs(dy) * 1.25 {
                direction = dx > 0 ? .right : .left
            } else if abs(dy) > abs(dx) * 1.25 {
                direction = dy > 0 ? .up : .down
            } else {
                return nil
            }
            fired = true
            return .swipe(direction)
        }
        if points.count == 2, origin == nil, !fired, stepZoom {
            let distance = hypot(points[0].x - points[1].x, (points[0].y - points[1].y) * 0.65)
            guard let span else {
                self.span = distance
                return nil
            }
            if abs(distance - span) > 0.055 {
                self.span = distance
                return .zoomStep(distance > span)
            }
        }
        if points.count > 3 { fired = true }
        return nil
    }
}

enum Gestures {
    static let touch = CGEventType(rawValue: 29)!
    static let dock = CGEventType(rawValue: 30)!
    static let subtype = CGEventField(rawValue: 110)!
    static let amount = CGEventField(rawValue: 113)!
    static let phase = CGEventField(rawValue: 132)!
    static func magnify(_ amount: Double, _ phase: Int64, at point: CGPoint) -> CGEvent? {
        guard amount.isFinite, abs(amount) <= 4, [1, 2, 4, 8].contains(phase), let event = CGEvent(source: nil)
        else { return nil }
        event.type = touch
        event.location = point
        event.setIntegerValueField(subtype, value: 8)
        event.setDoubleValueField(Self.amount, value: amount)
        event.setIntegerValueField(Self.phase, value: phase)
        return event
    }
}

// MultitouchSupport is optional. Only normalized contact positions are needed;
// the callback never passes framework-owned pointers to another thread.
private typealias Frame = @convention(c) (UnsafeRawPointer?, UnsafeRawPointer?, Int32, Double, Int32) -> Void
private typealias Register = @convention(c) (UnsafeRawPointer, Frame) -> Void
private typealias Start = @convention(c) (UnsafeRawPointer, Int32) -> Int32
private typealias Stop = @convention(c) (UnsafeRawPointer) -> Int32
private typealias DeviceList = @convention(c) () -> Unmanaged<CFArray>?
private let contactFrame: Frame = { device, buffer, count, timestamp, _ in
    guard let device, (0...16).contains(count) else { return }
    var points = [CGPoint]()
    if let buffer {
        for i in 0..<Int(count) {
            // MTTouch on Apple Silicon: timestamp aligned at 8, state at 20, normalized vector at 32.
            let record = buffer.advanced(by: i * 96)
            let state = record.loadUnaligned(fromByteOffset: 20, as: Int32.self)
            guard state == 3 || state == 4 else { continue }
            let x = record.loadUnaligned(fromByteOffset: 32, as: Float.self)
            let y = record.loadUnaligned(fromByteOffset: 36, as: Float.self)
            guard (0...1).contains(x), (0...1).contains(y) else { return }
            points.append(CGPoint(x: CGFloat(x), y: CGFloat(y)))
        }
    }
    let id = UInt(bitPattern: device)
    let snapshot = points
    DispatchQueue.main.async { TouchReader.active?.deliver(id, snapshot, timestamp) }
}

final class TouchReader {
    fileprivate static weak var active: TouchReader?
    private static let library = dlopen(
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
    private var devices: CFArray?
    private var ids = Set<UInt>()
    private var stopDevice: Stop?
    private var unregister: Register?
    private var callback: ((UInt, [CGPoint], Double) -> Void)?
    fileprivate func deliver(_ id: UInt, _ points: [CGPoint], _ time: Double) {
        if ids.contains(id) { callback?(id, points, time) }
    }
    func start(_ action: @escaping (UInt, [CGPoint], Double) -> Void) -> Bool {
        stop()
        guard let library = Self.library, let make = dlsym(library, "MTDeviceCreateList"),
            let add = dlsym(library, "MTRegisterContactFrameCallback"),
            let remove = dlsym(library, "MTUnregisterContactFrameCallback"),
            let begin = dlsym(library, "MTDeviceStart"), let end = dlsym(library, "MTDeviceStop"),
            let devices = unsafeBitCast(make, to: DeviceList.self)()?.takeRetainedValue()
        else { return false }
        self.devices = devices
        stopDevice = unsafeBitCast(end, to: Stop.self)
        unregister = unsafeBitCast(remove, to: Register.self)
        callback = action
        Self.active = self
        for index in 0..<CFArrayGetCount(devices) {
            guard let device = CFArrayGetValueAtIndex(devices, index) else { continue }
            unsafeBitCast(add, to: Register.self)(device, contactFrame)
            _ = unsafeBitCast(begin, to: Start.self)(device, 0)
            ids.insert(UInt(bitPattern: device))
        }
        return !ids.isEmpty
    }
    func stop() {
        if Self.active === self { Self.active = nil }
        for id in ids {
            guard let device = UnsafeRawPointer(bitPattern: id) else { continue }
            unregister?(device, contactFrame)
            _ = stopDevice?(device)
        }
        ids.removeAll()
        devices = nil
        callback = nil
    }
}
