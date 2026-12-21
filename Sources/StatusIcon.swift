import Cocoa

// A small template picture of the two Macs, drawn in their configured placement.
// The screen that currently shows the active pointer is filled with a cut-out arrow;
// the link between them shows whether the pair is paused, searching, or connected,
// and which way control is flowing.
struct StatusIcon: Equatable {
    enum Link: Equatable { case paused, searching(Int), idle, toPeer, fromPeer }
    var localLaptop: Bool
    var edge: PeerEdge
    var link: Link
    var pointerOnPeer = false
    var keysOnPeer = false

    static let size = NSSize(width: 32, height: 18)

    func image() -> NSImage {
        let icon = self
        let image = NSImage(size: Self.size, flipped: false) { _ in
            icon.draw()
            return true
        }
        image.isTemplate = true
        return image
    }

    private func draw() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let dim: CGFloat = link == .paused ? 0.4 : 1
        let peerFirst = edge.rawValue < 0
        // Top/bottom placement lifts one Mac a little above the other.
        let lift: CGFloat = edge == .top ? 2 : edge == .bottom ? -2 : 0
        let peerY = 3.25 + lift
        let localY = 3.25 - lift
        let left = (laptop: peerFirst ? !localLaptop : localLaptop, y: peerFirst ? peerY : localY, peer: peerFirst)
        let right = (laptop: peerFirst ? localLaptop : !localLaptop, y: peerFirst ? localY : peerY, peer: !peerFirst)
        context.setAlpha(dim)
        for (x, side) in [(CGFloat(0), left), (CGFloat(19), right)] {
            device(
                at: NSPoint(x: x, y: side.y), laptop: side.laptop,
                pointer: link != .paused && side.peer == pointerOnPeer,
                keys: link != .paused && side.peer == keysOnPeer && keysOnPeer != pointerOnPeer)
        }
        connector(from: NSPoint(x: 13.8, y: left.y + 7.5), to: NSPoint(x: 18.2, y: right.y + 7.5), peerFirst: peerFirst)
    }

    private func device(at origin: NSPoint, laptop: Bool, pointer: Bool, keys: Bool) {
        let screen = NSRect(x: origin.x + 1, y: origin.y + 3.5, width: 11, height: 8)
        NSColor.black.set()
        if laptop {
            NSBezierPath(roundedRect: NSRect(x: origin.x, y: origin.y + 1.6, width: 13, height: 1.4), xRadius: 0.7, yRadius: 0.7)
                .fill()
        } else {
            NSRect(x: origin.x + 6, y: origin.y + 1.8, width: 1, height: 1.7).fill()
            NSBezierPath(roundedRect: NSRect(x: origin.x + 4, y: origin.y + 1, width: 5, height: 1.1), xRadius: 0.55, yRadius: 0.55)
                .fill()
        }
        let frame = NSBezierPath(roundedRect: screen, xRadius: 1.6, yRadius: 1.6)
        if pointer {
            frame.fill()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            arrow(tip: NSPoint(x: screen.midX - 1.6, y: screen.maxY - 1.3)).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
        } else {
            let inset = NSBezierPath(roundedRect: screen.insetBy(dx: 0.6, dy: 0.6), xRadius: 1.1, yRadius: 1.1)
            inset.lineWidth = 1.2
            inset.stroke()
            if keys {
                for i in 0..<3 {
                    NSRect(x: screen.minX + 2.6 + CGFloat(i) * 2.2, y: screen.minY + 2, width: 1.4, height: 1.2).fill()
                }
            }
        }
    }

    private func arrow(tip: NSPoint) -> NSBezierPath {
        let path = NSBezierPath()
        let points: [(CGFloat, CGFloat)] = [(0, 0), (0, -5.6), (1.4, -4.3), (2.4, -6.2), (3.3, -5.8), (2.3, -3.9), (4.1, -3.9)]
        path.move(to: NSPoint(x: tip.x + points[0].0, y: tip.y + points[0].1))
        for p in points.dropFirst() { path.line(to: NSPoint(x: tip.x + p.0, y: tip.y + p.1)) }
        path.close()
        return path
    }

    private func connector(from a: NSPoint, to b: NSPoint, peerFirst: Bool) {
        NSColor.black.set()
        switch link {
        case .paused:
            return
        case .searching(let phase):
            for i in 0..<2 {
                let t = 0.25 + CGFloat(i) * 0.5
                let p = NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                NSGraphicsContext.current?.cgContext.setAlpha(phase % 2 == i ? 1 : 0.3)
                NSBezierPath(ovalIn: NSRect(x: p.x - 0.8, y: p.y - 0.8, width: 1.6, height: 1.6)).fill()
            }
            NSGraphicsContext.current?.cgContext.setAlpha(1)
        case .idle:
            line(a, b)
        case .toPeer, .fromPeer:
            // Arrow points at the Mac being controlled.
            let towardRight = (link == .toPeer) != peerFirst
            let (start, end) = towardRight ? (a, b) : (b, a)
            line(start, end)
            let dx = end.x - start.x, dy = end.y - start.y
            let length = max(0.1, (dx * dx + dy * dy).squareRoot())
            let ux = dx / length, uy = dy / length
            let head = NSBezierPath()
            head.move(to: NSPoint(x: end.x - ux * 2.4 - uy * 2.2, y: end.y - uy * 2.4 + ux * 2.2))
            head.line(to: end)
            head.line(to: NSPoint(x: end.x - ux * 2.4 + uy * 2.2, y: end.y - uy * 2.4 - ux * 2.2))
            head.lineWidth = 1.2
            head.lineCapStyle = .round
            head.lineJoinStyle = .round
            head.stroke()
        }
    }

    private func line(_ a: NSPoint, _ b: NSPoint) {
        let path = NSBezierPath()
        path.move(to: a)
        path.line(to: b)
        path.lineWidth = 1.2
        path.lineCapStyle = .round
        path.stroke()
    }
}
