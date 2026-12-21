import SwiftUI

// The overview: both Macs laid out the way they physically sit. Drag the other Mac
// around this one to change the placement. The keyboard and pointer badges show,
// and switch, where this Mac's input goes. The chip on the link opens channel details.

enum ChannelState {
    case off, idle, working, standby, ready, sending, parallel

    init(_ info: String, enabled: Bool, running: Bool) {
        if !enabled {
            self = .off
        } else if !running {
            self = .idle
        } else if info.hasPrefix("本机发送") {
            self = .sending
        } else if info.hasPrefix("并行发送") {
            self = .parallel
        } else if info.hasPrefix("已连接") {
            self = .ready
        } else if info.hasPrefix("待命") {
            self = .standby
        } else {
            self = .working
        }
    }
    var tint: Color {
        switch self {
        case .sending: return .accentColor
        case .ready, .parallel: return .green
        case .working: return .orange
        case .off, .idle, .standby: return .secondary
        }
    }
    var word: String {
        switch self {
        case .sending: return "本机发送"
        case .parallel: return "并行发送"
        case .ready: return "备用"
        case .working: return "连接中"
        case .standby: return "待命"
        case .idle: return "未开始"
        case .off: return "未启用"
        }
    }
    var live: Bool { self == .sending || self == .parallel || self == .ready }
}

extension Model {
    var direct: ChannelState { ChannelState(directInfo, enabled: transport == .auto, running: running) }
    var lan: ChannelState { ChannelState(lanInfo, enabled: transport != .bluetooth, running: running) }
    var radio: ChannelState { ChannelState(radioInfo, enabled: transport != .lan, running: running) }
    var keysAway: Bool { online && input.route.keyboardAway }
    var pointerAway: Bool { online && input.route.pointerAway }
    var channels: [(name: String, symbol: String, state: ChannelState, info: String)] {
        [
            ("Wi-Fi 直连", "wifi", direct, directInfo),
            ("局域网", "network", lan, lanInfo),
            ("蓝牙", "dot.radiowaves.left.and.right", radio, radioInfo),
        ]
    }
}

struct BridgeMap: View {
    @ObservedObject var model: Model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Plain State values: this project builds with swiftc, without the SwiftUI macro plugin.
    private let dragState = State(initialValue: CGSize.zero)
    private let detailState = State(initialValue: false)
    private var drag: CGSize {
        get { dragState.wrappedValue }
        nonmutating set { dragState.wrappedValue = newValue }
    }
    private var details: Bool {
        get { detailState.wrappedValue }
        nonmutating set { detailState.wrappedValue = newValue }
    }

    private static func systemIcon(_ name: String) -> NSImage? {
        let types = Bundle(path: "/System/Library/CoreServices/CoreTypes.bundle")
        return types?.url(forResource: name, withExtension: "icns").flatMap { NSImage(contentsOf: $0) }
    }
    private static let airIcon = systemIcon("com.apple.macbookair-13-2022-midnight")
    private static let miniIcon = systemIcon("com.apple.macmini-2020")

    var body: some View {
        let vertical = model.edge.vertical
        let first = tile(local: !model.edge.positive ? false : true, compact: vertical)
        let second = tile(local: !model.edge.positive ? true : false, compact: vertical)
        Group {
            if vertical {
                VStack(spacing: 0) { first; link(vertical: true); second }
            } else {
                HStack(spacing: 0) { first; link(vertical: false); second }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quinary))
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: model.keysAway)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: model.pointerAway)
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: model.edge)
    }

    // MARK: Devices

    private func tile(local: Bool, compact: Bool) -> some View {
        let name = local ? model.local : model.peer
        let laptop = name == "MacBook Air"
        let present = local || model.online
        let keys = present && local != model.keysAway
        let pointer = present && local != model.pointerAway
        let hosting = model.online && (keys || pointer)
        let icon = Group {
            if let image = laptop ? Self.airIcon : Self.miniIcon {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: laptop ? "laptopcomputer" : "macmini")
                    .font(.system(size: 28, weight: .light)).symbolRenderingMode(.hierarchical)
            }
        }
        .accessibilityHidden(true)
        let label = VStack(alignment: compact ? .leading : .center, spacing: 1) {
            Text(name).font(.headline)
            Text(local ? "本机" : model.online ? "已连接" : "未连接").font(.caption).foregroundStyle(.secondary)
        }
        let badges = HStack(spacing: 6) {
            badge("keyboard", on: keys, name: name, pointer: false)
            badge("cursorarrow", on: pointer, name: name, pointer: true)
        }
        let body = Group {
            if compact {
                HStack(spacing: 12) {
                    icon.frame(width: 40, height: 32)
                    label
                    Spacer(minLength: 8)
                    badges
                }
                .padding(.horizontal, 14)
                .frame(width: 300, height: 52)
            } else {
                VStack(spacing: 5) {
                    icon.frame(width: 52, height: 40)
                    label
                    badges
                }
                .frame(width: 150, height: 124)
            }
        }
        return body
            .opacity(present ? 1 : 0.55)
            .background {
                RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.background)
                    .shadow(color: .black.opacity(local ? 0.06 : drag == .zero ? 0.06 : 0.2), radius: drag == .zero ? 1.5 : 6, y: 1)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(
                        hosting ? AnyShapeStyle(Color.accentColor.opacity(0.6)) : AnyShapeStyle(.separator),
                        lineWidth: hosting ? 1.5 : 1)
            }
            .offset(local ? .zero : drag)
            .zIndex(local ? 0 : 1)
            .gesture(local ? nil : place)
            .contextMenu {
                if !local {
                    ForEach(PeerEdge.allCases, id: \.self) { edge in
                        Button("放在本机\(edge.title)") { model.edge = edge }
                    }
                }
            }
            .help(local ? "" : "拖动 \(name) 调整摆放位置，两台 Mac 会自动同步")
            .accessibilityElement(children: .contain)
            .accessibilityLabel(
                "\(name)，\(local ? "本机" : "在本机\(model.edge.title)")" + (keys ? "，键盘在此" : "") + (pointer ? "，指针在此" : ""))
    }

    // Drop the other Mac on whichever side of this one is closest to where it was released.
    private var place: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { drag = $0.translation }
            .onEnded { value in
                let base: CGSize
                switch model.edge {
                case .right: base = .init(width: 180, height: 0)
                case .left: base = .init(width: -180, height: 0)
                case .top: base = .init(width: 0, height: -86)
                case .bottom: base = .init(width: 0, height: 86)
                }
                let x = base.width + value.translation.width
                let y = (base.height + value.translation.height) * 2
                let edge: PeerEdge = abs(x) >= abs(y) ? (x > 0 ? .right : .left) : (y > 0 ? .bottom : .top)
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.3)) {
                    model.edge = edge
                    drag = .zero
                }
            }
    }

    private func badge(_ symbol: String, on: Bool, name: String, pointer: Bool) -> some View {
        let device = pointer ? "指针" : "键盘"
        let hint = on ? "本机\(device)正在控制 \(name)" : "把本机\(device)切换到 \(name)"
        return Button {
            guard model.online else { return }
            let targetAway = name == model.peer
            if pointer {
                if model.pointerAway != targetAway { model.input.togglePointer() }
            } else if model.keysAway != targetAway {
                model.input.choose(
                    model.pointerAway ? (targetAway ? .both : .pointer) : (targetAway ? .keyboard : .local))
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(on ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .frame(width: 28, height: 20)
                .background(Capsule().fill(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear)))
                .overlay(Capsule().strokeBorder(on ? AnyShapeStyle(.clear) : AnyShapeStyle(.quaternary)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!model.online)
        .help(model.online ? hint : "连接后可切换")
        .accessibilityLabel(hint)
    }

    // MARK: Link

    private var tint: Color {
        if !model.running { return .secondary }
        if !model.online { return .orange }
        return model.channels.first { $0.state == .sending }?.state.tint ?? .green
    }

    private var chip: String {
        if !model.running { return "已暂停" }
        if !model.online { return "连接中…" }
        let active = model.channels.first { $0.state == .sending } ?? model.channels.first { $0.state.live }
        return [active?.name, model.rtt.isEmpty ? nil : model.rtt].compactMap { $0 }.joined(separator: " · ")
    }

    private func link(vertical: Bool) -> some View {
        ZStack {
            Wire(vertical: vertical)
                .stroke(
                    tint.opacity(model.online ? 0.7 : 0.45),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: model.online ? [] : [3, 4]))
            Button {
                details.toggle()
            } label: {
                HStack(spacing: 5) {
                    Circle().fill(tint).frame(width: 6, height: 6)
                    Text(chip).monospacedDigit()
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(model.online ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(Capsule().fill(.background))
                .overlay(Capsule().strokeBorder(.separator))
                .fixedSize()
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("查看连接通道")
            .popover(isPresented: detailState.projectedValue, arrowEdge: .bottom) { channelDetails }
        }
        .frame(minWidth: vertical ? nil : 110, maxWidth: vertical ? nil : .infinity)
        .frame(height: vertical ? 44 : 124)
    }

    private var channelDetails: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.channels, id: \.name) { channel in
                HStack(spacing: 8) {
                    Image(systemName: channel.symbol).frame(width: 18)
                    Text(channel.name)
                    Spacer(minLength: 16)
                    Text(channel.state == .off ? "未启用" : channel.info)
                        .foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    Circle().fill(channel.state.tint).frame(width: 6, height: 6)
                        .opacity(channel.state == .off ? 0.35 : 1)
                }
                .foregroundStyle(channel.state == .off ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
            }
            Divider()
            Group {
                LabeledContent("最近 120 次往返", value: model.online ? model.recentLatency : "—")
                LabeledContent(
                    "本次意外断开", value: model.drops > 0 ? "\(model.drops) 次 · \(model.lastDrop)" : "0 次")
            }
            .font(.callout).monospacedDigit()
        }
        .padding(14)
        .frame(width: 340)
    }
}

private struct Wire: Shape {
    let vertical: Bool
    func path(in rect: CGRect) -> Path {
        var path = Path()
        if vertical {
            path.move(to: CGPoint(x: rect.midX, y: rect.minY + 4))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - 4))
        } else {
            path.move(to: CGPoint(x: rect.minX + 6, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX - 6, y: rect.midY))
        }
        return path
    }
}
