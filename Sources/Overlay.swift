import Cocoa
import SwiftUI

// What the Mac that lost the pointer shows in place of its cursor.
enum CursorStyle: String, CaseIterable, Identifiable {
    case hide, dim, keep
    var id: Self { self }
    var title: String {
        switch self {
        case .hide: return "隐藏"
        case .dim: return "非激活样式"
        case .keep: return "保持原样"
        }
    }
}

// Quartz coordinates are top-left based on the primary display; AppKit's are bottom-left.
private func appKit(_ p: CGPoint) -> CGPoint {
    CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - p.y)
}

private func overlayPanel(_ frame: NSRect) -> NSPanel {
    let panel = NSPanel(
        contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.isReleasedWhenClosed = false
    panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    return panel
}

// MARK: Cursor veil

// While the local pointing device drives the other Mac, the local cursor is
// frozen in place and hidden. A background app may only hide the cursor after
// opting in through the WindowServer connection property below.
final class CursorVeil {
    private typealias Connection = @convention(c) () -> Int32
    private typealias SetProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
    private typealias Visible = @convention(c) () -> Int32
    private var engaged = false
    private var hidden = false
    private var ghost: NSPanel?
    private var shield: NSPanel?
    private let isVisible: Visible?
    private(set) var canHide = false

    init() {
        let any = UnsafeMutableRawPointer(bitPattern: -2)
        isVisible = dlsym(any, "CGCursorIsVisible").map { unsafeBitCast($0, to: Visible.self) }
        guard let main = dlsym(any, "_CGSDefaultConnection") ?? dlsym(any, "CGSMainConnectionID"),
            let set = dlsym(any, "CGSSetConnectionProperty")
        else { return }
        let cid = unsafeBitCast(main, to: Connection.self)()
        canHide =
            unsafeBitCast(set, to: SetProperty.self)(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
            == 0
    }

    func engage(at point: CGPoint, style: CursorStyle) {
        guard !engaged else { return }
        engaged = true
        // Keep the cursor still so it does not slide along the edge while the
        // physical mouse is driving the other Mac. Deltas still reach the event tap.
        CGAssociateMouseAndMouseCursorPosition(0)
        guard style != .keep else { return }
        if canHide { showShield(at: point) }
        if canHide, CGDisplayHideCursor(CGMainDisplayID()) == .success { hidden = true }
        let stillVisible = !hidden || (isVisible?() ?? 0) != 0
        if style == .dim || stillVisible { showGhost(at: point, overCursor: stillVisible) }
    }

    func release() {
        guard engaged else { return }
        engaged = false
        ghost?.orderOut(nil)
        ghost = nil
        shield?.orderOut(nil)
        shield = nil
        if hidden {
            CGDisplayShowCursor(CGMainDisplayID())
            hidden = false
        }
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    // The window under the cursor decides what it looks like. Over the Dock or
    // the menu bar that is another app, which shows it again and ignores our
    // hide. A tiny, practically invisible window of our own under the frozen
    // cursor keeps it ours. The cursor stays where it is: moving it while the
    // mouse is detached freezes the physical mouse.
    private func showShield(at point: CGPoint) {
        let p = appKit(point)
        let side: CGFloat = 32
        let panel = overlayPanel(NSRect(x: p.x - side / 2, y: p.y - side / 2, width: side, height: side))
        panel.ignoresMouseEvents = false
        panel.backgroundColor = NSColor(white: 0, alpha: 0.01)
        panel.level = .screenSaver
        panel.contentView = BlankCursorView()
        panel.orderFrontRegardless()
        shield = panel
        BlankCursorView.blank.set()
        for delay in [0.05, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard self?.shield != nil else { return }
                BlankCursorView.blank.set()
            }
        }
    }

    // A faded arrow with a small badge: the pointer is parked, not active.
    private func showGhost(at point: CGPoint, overCursor: Bool) {
        let arrow = NSCursor.arrow
        let size = arrow.image.size
        let badge: CGFloat = 14
        let origin = appKit(point)
        let frame = NSRect(
            x: origin.x - arrow.hotSpot.x, y: origin.y - (size.height + badge / 2) + arrow.hotSpot.y,
            width: size.width + badge, height: size.height + badge / 2)
        let panel = overlayPanel(frame)
        panel.contentView = NSHostingView(
            rootView: ParkedCursor(image: arrow.image, overCursor: overCursor).frame(
                width: frame.width, height: frame.height, alignment: .topLeading))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 1
        }
        ghost = panel
    }
}

private final class BlankCursorView: NSView {
    static let blank = NSCursor(image: NSImage(size: NSSize(width: 16, height: 16)), hotSpot: .zero)
    override func resetCursorRects() { addCursorRect(bounds, cursor: Self.blank) }
}

private struct ParkedCursor: View {
    let image: NSImage
    let overCursor: Bool
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(nsImage: image)
                .opacity(overCursor ? 0 : 0.35)
                .saturation(0)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Image(systemName: "arrow.up.forward.app.fill")
                .font(.system(size: 10, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.secondary)
                .padding(1)
                .background(Circle().fill(.ultraThinMaterial))
                .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
        }
    }
}

// MARK: Crossing hint

final class CrossingHint {
    private final class State: ObservableObject {
        @Published var shown = false
    }
    private var live: [NSPanel] = []

    // Vertical arrivals show the source first and destination second.
    func show(at point: CGPoint, edge: Int, leftName: String, rightName: String, towardRight: Bool, arriving: Bool) {
        let p = appKit(point)
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) ?? NSScreen.main
        else { return }
        let area = screen.frame
        let size = NSSize(width: 340, height: 220)
        var frame = NSRect(origin: .zero, size: size)
        switch edge {
        case -1: frame.origin.x = area.minX
        case 1: frame.origin.x = area.maxX - size.width
        default: frame.origin.x = min(max(p.x - size.width / 2, area.minX), area.maxX - size.width)
        }
        frame.origin.y = min(max(p.y - size.height / 2, area.minY), area.maxY - size.height)
        // Keep the glow centred on the crossing point even near the top or bottom.
        let offset = abs(edge) == 2 ? frame.midX - p.x : p.y - frame.midY
        let state = State()
        let panel = overlayPanel(frame)
        panel.contentView = NSHostingView(
            rootView: HintView(
                state: state, edge: edge, left: leftName, right: rightName, towardRight: towardRight,
                offset: -offset, arriving: arriving))
        panel.orderFrontRegardless()
        live.append(panel)
        let hold = arriving ? 0.85 : 0.5
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { state.shown = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
            withAnimation(.easeIn(duration: 0.38)) { state.shown = false }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + hold + 0.45) { [weak self] in
            panel.orderOut(nil)
            self?.live.removeAll { $0 === panel }
        }
        // A fast back-and-forth should not stack old hints.
        if live.count > 3 {
            live.removeFirst().orderOut(nil)
        }
    }

    private struct HintView: View {
        @ObservedObject var state: State
        let edge: Int
        let left: String
        let right: String
        let towardRight: Bool
        let offset: CGFloat
        let arriving: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var glow: some View {
            let tint = Color.accentColor
            return ZStack {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0), tint.opacity(0.55), tint.opacity(0)], startPoint: .top,
                            endPoint: .bottom)
                    )
                    .frame(width: 14, height: 190)
                    .blur(radius: 8)
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [tint.opacity(0), tint, tint.opacity(0)], startPoint: .top, endPoint: .bottom)
                    )
                    .frame(width: 3, height: 150)
            }
            .scaleEffect(x: 1, y: state.shown || reduceMotion ? 1 : 0.35)
            .opacity(state.shown ? 1 : 0)
        }

        private var label: some View {
            HStack(spacing: 7) {
                Text(left).foregroundStyle(abs(edge) == 2 || towardRight ? .secondary : .primary)
                Image(systemName: abs(edge) == 2 ? (towardRight ? "arrow.down" : "arrow.up") : (towardRight ? "arrow.right" : "arrow.left"))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.accentColor)
                Text(right).foregroundStyle(abs(edge) == 2 || towardRight ? .primary : .secondary)
            }
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
            .opacity(state.shown ? 1 : 0)
            .offset(x: abs(edge) == 2 ? 0 : slide, y: abs(edge) == 2 ? slide : 0)
        }

        private var slide: CGFloat {
            reduceMotion || state.shown ? 0 : (towardRight ? -10 : 10)
        }

        var body: some View {
            Group {
                if abs(edge) == 2 {
                    ZStack {
                        glow.rotationEffect(.degrees(90)).frame(width: 190, height: 14).offset(x: offset)
                        if arriving { label.offset(y: edge < 0 ? 40 : -40) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge < 0 ? .top : .bottom)
                } else if edge < 0 {
                    HStack(spacing: 10) {
                        glow.frame(width: 14)
                        if arriving { label }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if edge > 0 {
                    HStack(spacing: 10) {
                        if arriving { label }
                        glow.frame(width: 14)
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    label.frame(maxWidth: .infinity)
                }
            }
            .offset(y: abs(edge) == 2 ? 0 : offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)
        }
    }
}
