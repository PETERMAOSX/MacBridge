import SwiftUI

struct Panel: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 14)
            BridgeMap(model: model).padding(.horizontal, 20)
            Picker("页面", selection: $model.tab) {
                Text("设备连接").tag(0)
                Text("键盘与指针").tag(1)
                Text("触控手势").tag(3)
                Text("快捷键").tag(2)
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 440).padding(.top, 16)
            Form {
                if model.tab == 0 { connection }
                if model.tab == 1 { controls }
                if model.tab == 2 { shortcuts }
                if model.tab == 3 { gestures }
            }.formStyle(.grouped).scrollContentBackground(.hidden)
            Divider()
            footer
        }
        .frame(minWidth: 560, idealWidth: 580, minHeight: 660, idealHeight: 720)
        .alert("重置这台 Mac 的配对？", isPresented: $model.confirming) {
            Button("取消", role: .cancel) {}
            Button("重置配对", role: .destructive) { model.forget() }
        } message: {
            Text("将断开连接并删除本机钥匙串中的配对码。重新配对时请在两台 Mac 上都重置。")
        }
    }

    // MARK: Header

    private var statusTint: Color { model.online ? .green : model.running ? .orange : .secondary }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high).frame(width: 40, height: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("MacBridge").font(.title3.weight(.semibold))
                HStack(spacing: 6) {
                    Circle().fill(statusTint).frame(width: 7, height: 7)
                    Text(model.message).lineLimit(1).truncationMode(.tail).help(model.message)
                    if model.online && !model.rtt.isEmpty {
                        Text(model.rtt).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Group {
                if model.running {
                    Button {
                        model.pause()
                    } label: {
                        Label("暂停共享", systemImage: "pause.fill").frame(minWidth: 86)
                    }
                    .help("暂停双向共享（⌃⌥Esc）")
                } else {
                    Button {
                        model.start()
                    } label: {
                        Label("开始共享", systemImage: "play.fill").frame(minWidth: 86)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canStart)
                    .help(startHint)
                }
            }
            .controlSize(.large)
        }
    }

    private var startHint: String {
        if !model.access || !model.monitor { return "请先在「设备连接」中授予权限" }
        if model.needsKeychain { return "请先重试读取钥匙串" }
        if !model.saved && PairKey(model.code) == nil { return "请先在「设备连接」中完成配对" }
        return "开始与\(model.peer)双向共享"
    }

    private var footer: some View {
        HStack {
            Label("⌃⌥Esc 立即停止双向共享", systemImage: "escape")
            Spacer()
            Button("退出 MacBridge") { NSApp.terminate(nil) }.buttonStyle(.link)
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 20).padding(.vertical, 11)
    }

    // MARK: 设备连接

    @ViewBuilder var connection: some View {
        Section {
            permission("辅助功能", "控制键盘和指针", model.access, true)
            permission("输入监控", "识别本机按键、点击和滚动", model.monitor, false)
        } header: {
            Text("本机权限")
        }
        Section {
            if model.saved {
                LabeledContent("本机", value: model.local)
                LabeledContent("对端", value: model.peer)
                HStack {
                    if model.needsKeychain {
                        Label("无法读取钥匙串", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("重试读取钥匙串") { model.reloadPairing() }
                    } else {
                        Label("配对码已存入钥匙串", systemImage: "key.fill").foregroundStyle(.secondary)
                        Spacer()
                    }
                    Button("重置配对…") { model.confirming = true }
                }
            } else {
                Picker("这台电脑", selection: $model.mini) {
                    Text("Mac mini").tag(true)
                    Text("MacBook Air").tag(false)
                }.pickerStyle(.segmented)
                    .onChange(of: model.mini) { _, mini in
                        model.code = ""
                        model.edge = mini ? .left : .right
                        model.copied = false
                    }
                if model.mini {
                    if model.code.isEmpty {
                        HStack {
                            Text("在这台 mini 上生成配对码，再到 Air 输入。")
                            Spacer()
                            Button("生成配对码") { model.code = PairKey().code }
                        }
                    } else {
                        HStack(spacing: 10) {
                            Text(model.code)
                                .font(.system(.body, design: .monospaced).weight(.medium))
                                .textSelection(.enabled)
                            Spacer()
                            Button {
                                model.copyPairCode()
                            } label: {
                                Label(
                                    model.copied ? "已复制" : "复制",
                                    systemImage: model.copied ? "checkmark" : "doc.on.doc")
                            }
                        }
                        if model.copied {
                            Text("请在 90 秒内粘贴到 Air，之后将尝试清空本机剪贴板。").foregroundStyle(.secondary)
                        }
                    }
                    Text("先在 Air 输入此码，再分别点「开始共享」。配对码可控制两台电脑，请勿发给他人。")
                        .foregroundStyle(.secondary)
                } else {
                    SecureField("配对码", text: $model.code, prompt: Text("输入或粘贴 mini 生成的配对码"))
                    if !model.code.isEmpty {
                        let valid = PairKey(model.code) != nil
                        Label(
                            valid ? "格式正确，请在两台 Mac 上开始共享" : "需要 32 位十六进制字符，可含分隔符",
                            systemImage: valid ? "checkmark.circle.fill" : "exclamationmark.circle"
                        )
                        .foregroundStyle(valid ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                    }
                }
            }
            if !model.mini && model.transport != .bluetooth {
                TextField("mini 地址", text: $model.host, prompt: Text("留空自动发现，或填局域网 IP"))
                    .disabled(model.running)
            }
        } header: {
            Text("双向配对")
        } footer: {
            Text("连接时请允许访问本地网络。两端均可控制对方，无需共享屏幕。关闭窗口后可从菜单栏重新打开。")
        }
        Section {
            Picker("通道", selection: $model.transport) {
                ForEach(Transport.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).disabled(model.running)
            channel("Wi-Fi 直连", "wifi", model.direct, model.directInfo)
            channel("局域网", "network", model.lan, model.lanInfo)
            channel("蓝牙", "dot.radiowaves.left.and.right", model.radio, model.radioInfo)
        } header: {
            Text("连接方式")
        } footer: {
            Text(
                model.running
                    ? "修改通道前请先暂停共享。"
                    : "自动模式按延迟选主通道。Wi-Fi 直连和局域网可同时发送，先到的输入生效。蓝牙可在网络卡顿时接管。")
        }
        Section("连接诊断") {
            LabeledContent("最近 120 次往返", value: model.online ? model.recentLatency : "—").monospacedDigit()
            LabeledContent("本次启动后意外断开", value: "\(model.drops) 次").monospacedDigit()
            LabeledContent("最近一次", value: model.drops > 0 ? model.lastDrop : "—")
        }
    }

    private func channel(_ title: String, _ symbol: String, _ state: ChannelState, _ info: String) -> some View {
        LabeledContent {
            HStack(spacing: 6) {
                Text(state == .off ? "未启用" : info).monospacedDigit().lineLimit(1).truncationMode(.middle)
                Circle().fill(state.tint).frame(width: 7, height: 7).opacity(state == .off ? 0.35 : 1)
            }
            .help(info)
        } label: {
            Label(title, systemImage: symbol)
        }
        .foregroundStyle(state == .off ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
    }

    func permission(_ title: String, _ detail: String, _ granted: Bool, _ ax: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.title3)
                .foregroundStyle(granted ? AnyShapeStyle(.green) : AnyShapeStyle(.orange))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Text("已允许").foregroundStyle(.secondary)
            } else {
                Button("去授权…") { model.request(ax) }
            }
        }
    }

    // MARK: 键盘与指针

    private func summary(_ mode: Mode) -> String {
        switch mode {
        case .follow: return "两把键盘都跟随最近一次点击所在的 Mac。移动和滚动不会改变输入目标。"
        case .local: return "本机键盘留在本机，并暂停指针越界。对端仍可控制这台 Mac。"
        case .keyboard: return "本机键盘固定送往对端，指针留在本机。"
        case .both: return "本机键盘和指针都送往对端。"
        case .pointer: return "本机指针送往对端，键盘留在本机。"
        }
    }

    @ViewBuilder var controls: some View {
        Section {
            Picker("控制模式", selection: Binding(get: { model.input.route.mode }, set: { model.input.choose($0) })) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }.disabled(!model.online)
            Text(model.online ? summary(model.input.route.mode) : "连接后可选择。每次建立连接时默认智能跟随。")
                .foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
        } header: {
            Text("这台 Mac 的输入设备")
        } footer: {
            Text("点上方设备下的图标可切换指针或键盘。单独切换键盘会退出智能跟随。")
        }
        Section("跨屏") {
            Toggle("允许指针推过屏幕边缘", isOn: $model.edges)
            Picker("\(model.peer) 在本机的", selection: $model.edge) {
                ForEach(PeerEdge.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).disabled(!model.edges)
            Text(
                "两台 Mac 请选择相反方向。「仅本机」下暂停跨屏。"
                    + (Shortcuts.name(model.shortcuts.codes[1]).map { "按 \($0) 收回指针。" } ?? "点上方设备下的图标可收回指针。")
            ).foregroundStyle(.secondary)
        }
        Section {
            Toggle("穿屏时显示方向提示", isOn: $model.crossHints)
            Picker("不在控制中的光标", selection: $model.cursorStyle) {
                ForEach(CursorStyle.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
        } header: {
            Text("穿屏体验")
        } footer: {
            Text(cursorNote)
        }
    }

    private var cursorNote: String {
        switch model.cursorStyle {
        case .hide: return "指针去了另一台 Mac 后，本机光标原地隐藏，回来时在交接处重新出现。"
        case .dim: return "本机光标原地变为半透明并带角标，表示控制在另一台 Mac 上。"
        case .keep: return "本机光标保持可见，但会停在原处，不再随鼠标移动。"
        }
    }

    // MARK: 触控手势

    @ViewBuilder var gestures: some View {
        Section("跟随本机指针") {
            Toggle("转发高级触控手势", isOn: $model.gestures)
            LabeledContent("状态", value: model.gestureInfo)
            Text("将触控板指针送到另一台 Mac 后，手势才会跟过去。只切换键盘时仍在本机生效。").foregroundStyle(.secondary)
        }
        Section {
            ForEach(Array(model.input.gestureMap.summary.enumerated()), id: \.offset) { _, row in
                LabeledContent(row.0, value: row.1)
            }
            Toggle("反转左右切换方向", isOn: $model.reversed)
        } header: {
            Text("系统手势 · 跟随本机触控板设置")
        } footer: {
            Text("按这台 Mac「系统设置 › 触控板」里的设置识别，在另一台 Mac 上执行同样的操作。修改系统设置后，下一次把指针送过去时生效。")
        }
        .disabled(!model.gestures)
        .onAppear {
            model.input.gestureMap = GestureMap.current()
            model.objectWillChange.send()
        }
        Section("双指捏合与旋转") {
            Picker("缩放方式", selection: $model.stepZoom) {
                Text("原生连续").tag(false)
                Text("分级缩放").tag(true)
            }.pickerStyle(.segmented)
            Text("原生模式在对端指针处缩放和旋转。应用不响应时，可改用分级模式向前台应用发送 ⌘+ 或 ⌘−。").foregroundStyle(.secondary)
        }.disabled(!model.gestures)
    }

    // MARK: 快捷键

    @ViewBuilder var shortcuts: some View {
        Section("本机键盘 · 按美式键位设置") {
            ForEach(Shortcuts.labels.indices, id: \.self) { index in
                Picker(Shortcuts.labels[index], selection: $model.shortcuts.codes[index]) {
                    Text("无").tag(Shortcuts.none)
                    Divider()
                    ForEach(Shortcuts.choices, id: \.self) { key in
                        Text("⌃⌥" + String(Shortcuts.letters[key])).tag(key)
                            .disabled(key != model.shortcuts.codes[index] && model.shortcuts.codes.contains(key))
                    }
                }
            }
            LabeledContent("暂停连接并收回本机控制", value: "⌃⌥Esc")
        }
        Section {
            Button("全部设为无") { model.shortcuts = Shortcuts() }
            Button("使用建议组合（⌃⌥K / T / A / S）") { model.shortcuts = Shortcuts(Shortcuts.suggested) }
            Text("⌃ 表示 Control，⌥ 表示 Option。组合键在松开后切换目标。")
            Text("如果同时开启了 Apple 通用控制，建议在「显示器」的高级设置中关闭指针跨设备移动，保留接力和通用剪贴板。")
        }
    }
}
