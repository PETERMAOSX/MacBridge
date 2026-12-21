import SwiftUI

// The always-visible overview: both Macs in their physical order, which one the
// local keyboard and pointer currently drive, and the state of each channel.
// Every slot keeps a fixed size so live updates never move the layout.

enum ChannelState {
    case off, idle, working, ready, sending, parallel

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
        } else {
            self = .working
        }
    }
    var tint: Color {
        switch self {
        case .sending: return .accentColor
        case .ready, .parallel: return .green
        case .working: return .orange
        case .off, .idle: return .secondary
        }
    }
    var word: String {
        switch self {
        case .sending: return "本机发送"
        case .parallel: return "并行发送"
        case .ready: return "备用"
        case .working: return "连接中"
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
}

struct BridgeMap: View {
    @ObservedObject var model: Model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static func systemIcon(_ name: String) -> NSImage? {
        let types = Bundle(path: "/System/Library/CoreServices/CoreTypes.bundle")
        return types?.url(forResource: name, withExtension: "icns").flatMap { NSImage(contentsOf: $0) }
    }
    private static let airIcon = systemIcon("com.apple.macbookair-13-2022-midnight")
    private static let miniIcon = systemIcon("com.apple.macmini-2020")

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 0) {
                if model.edge.positive {
                    tile(local: true)
                    bridge(towardRight: true)
                    tile(local: false)
                } else {
                    tile(local: false)
                    bridge(towardRight: false)
                    tile(local: true)
                }
            }
            .padding(14)
            Divider().opacity(0.6)
            routes.padding(.horizontal, 16).frame(height: 40)
        }
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.quinary)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator.opacity(0.6))
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: model.keysAway)
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: model.pointerAway)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: model.online)
    }

    // MARK: Devices

    private func tile(local: Bool) -> some View {
        let name = local ? model.local : model.peer
        let laptop = name == "MacBook Air"
        let keys = local != model.keysAway
        let pointer = local != model.pointerAway
        let present = local || model.online
        let hosting = model.online && (keys || pointer)
        return VStack(spacing: 4) {
            Group {
                if let icon = laptop ? Self.airIcon : Self.miniIcon {
                    Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                } else {
                    Image(systemName: laptop ? "laptopcomputer" : "macmini")
                        .font(.system(size: 30, weight: .light)).symbolRenderingMode(.hierarchical)
                }
            }
            .frame(width: 64, height: 54)
            .accessibilityHidden(true)
            VStack(spacing: 1) {
                Text(model.edge.vertical ? (name + " · " + ((local != model.edge.positive) ? "下" : "上")) : name).font(.headline)
                Text(local ? "本机" : model.online ? "对端 · 已连接" : "对端 · 未连接")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                token("keyboard", on: keys && present, name: name, pointer: false)
                token("cursorarrow", on: pointer && present, name: name, pointer: true)
            }
        }
        .opacity(present ? 1 : 0.55)
        .frame(width: 148, height: 132)
        .background {
            RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.background)
                .shadow(color: .black.opacity(0.06), radius: 1.5, y: 1)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    hosting ? AnyShapeStyle(Color.accentColor.opacity(0.55)) : AnyShapeStyle(.separator),
                    lineWidth: hosting ? 1.5 : 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "\(name)，\(local ? "本机" : "对端")" + (keys && present ? "，本机键盘在此" : "")
                + (pointer && present ? "，本机指针在此" : ""))
    }

    private func token(_ symbol: String, on: Bool, name: String, pointer: Bool) -> some View {
        let device = pointer ? "指针" : "键盘"
        let hint = on ? "\(device)正在控制 \(name)" : "将\(device)切换到 \(name)"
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
                .frame(width: 30, height: 22)
                .background {
                    Capsule().fill(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear))
                }
                .overlay {
                    Capsule().strokeBorder(on ? AnyShapeStyle(.clear) : AnyShapeStyle(.quaternary), lineWidth: 1)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!model.online)
        .help(model.online ? hint : "连接后可切换")
        .accessibilityLabel(hint)
    }

    // MARK: Channels

    private func bridge(towardRight: Bool) -> some View {
        VStack(spacing: 6) {
            if model.transport == .auto {
                lane("Wi-Fi 直连", "wifi", model.direct, model.directInfo, towardRight)
            }
            lane("局域网", "network", model.lan, model.lanInfo, towardRight)
            lane("蓝牙", "dot.radiowaves.left.and.right", model.radio, model.radioInfo, towardRight)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 6)
    }

    private func lane(_ title: String, _ symbol: String, _ state: ChannelState, _ info: String, _ towardRight: Bool)
        -> some View
    {
        let wire = state.live ? AnyShapeStyle(state.tint.opacity(0.75)) : AnyShapeStyle(.quaternary)
        return VStack(spacing: 4) {
            HStack(spacing: 0) {
                Capsule().fill(wire).frame(height: 2)
                HStack(spacing: 4) {
                    if (state == .sending || state == .parallel) && !towardRight {
                        Image(systemName: "chevron.left").font(.system(size: 8, weight: .heavy))
                    }
                    Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                    Text(title).font(.caption.weight(.medium))
                    if (state == .sending || state == .parallel) && towardRight {
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .heavy))
                    }
                }
                .foregroundStyle(state.live ? AnyShapeStyle(state.tint) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background {
                    Capsule().fill(
                        state.live ? AnyShapeStyle(state.tint.opacity(0.12)) : AnyShapeStyle(.background))
                }
                .overlay {
                    Capsule().strokeBorder(
                        state.live ? AnyShapeStyle(state.tint.opacity(0.4)) : AnyShapeStyle(.separator))
                }
                .fixedSize()
                Capsule().fill(wire).frame(height: 2)
            }
            HStack(spacing: 4) {
                Circle().fill(state.tint).frame(width: 5, height: 5)
                    .opacity(state == .off ? 0.4 : 1)
                Text(detail(state, info)).lineLimit(1).truncationMode(.tail)
            }
            .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
            .frame(height: 14)
        }
        .help("\(title)：\(state == .off ? "未启用" : info)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)通道，\(state == .off ? "未启用" : info)")
    }

    private func detail(_ state: ChannelState, _ info: String) -> String {
        switch state {
        case .off, .idle: return state.word
        case .sending, .ready, .parallel:
            let tail = info.components(separatedBy: " · ").dropFirst().joined(separator: " · ")
            return tail.isEmpty ? state.word : "\(state.word) · \(tail)"
        case .working: return info
        }
    }

    // MARK: Route summary

    private var routes: some View {
        HStack(spacing: 18) {
            HStack(spacing: 6) {
                Image(systemName: "keyboard").foregroundStyle(.secondary)
                Text("键盘").foregroundStyle(.secondary)
                Text(model.keys).fontWeight(.semibold)
                    .foregroundStyle(model.keysAway ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
            }
            HStack(spacing: 6) {
                Image(systemName: "cursorarrow").foregroundStyle(.secondary)
                Text("鼠标与触控板").foregroundStyle(.secondary)
                Text(model.pointer).fontWeight(.semibold)
                    .foregroundStyle(model.pointerAway ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
            }
            Spacer(minLength: 8)
            Text(model.online ? model.input.route.mode.rawValue : "未连接")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8).frame(height: 20)
                .background(Capsule().fill(.quaternary.opacity(0.6)))
        }
        .font(.callout)
        .lineLimit(1)
    }
}
