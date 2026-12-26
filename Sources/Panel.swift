import SwiftUI

// Two states: a short setup checklist until this Mac is authorized and paired,
// then one compact control surface with three tabs.
struct Panel: View {
    @ObservedObject var model: Model

    private var ready: Bool { model.saved && model.access && model.monitor && !model.needsKeychain }

    var body: some View {
        Group {
            if ready { main } else { Setup(model: model) }
        }
        .frame(minWidth: 500, idealWidth: 520, minHeight: 560, idealHeight: 620)
        .alert("重置这台 Mac 的配对？", isPresented: $model.confirming) {
            Button("取消", role: .cancel) {}
            Button("重置配对", role: .destructive) { model.forget() }
        } message: {
            Text("将断开连接并删除本机钥匙串中的配对码。重新配对时请在两台 Mac 上都重置。")
        }
    }

    // MARK: Main

    private var main: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 22).padding(.top, 4).padding(.bottom, 12)
            BridgeMap(model: model).padding(.horizontal, 20)
            Picker("页面", selection: $model.tab) {
                Text("控制").tag(0)
                Text("手势").tag(1)
                Text("通用").tag(2)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 240).padding(.top, 14)
            Form {
                switch model.tab {
                case 1: gestures
                case 2: general
                default: controls
                }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden)
        }
    }

    private var sharing: Binding<Bool> {
        Binding(get: { model.running }, set: { $0 ? model.start() : model.userPause() })
    }

    private var title: String {
        if !model.running { return "共享已暂停" }
        return model.online ? "已连接 \(model.peer)" : "正在寻找 \(model.peer)"
    }

    private var subtitle: String {
        if model.shareClipboard && ["MiB/s", "⌘V", "续传"].contains(where: { model.clipboardStatus.contains($0) }) {
            return model.clipboardStatus
        }
        if model.online { return model.input.route.mode.rawValue + " · " + summary(model.input.route.mode) }
        if !model.running { return model.autoConnect ? "已手动暂停，打开开关继续" : "打开开关开始共享" }
        return model.message
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title3.weight(.semibold))
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    .help(subtitle)
            }
            Spacer(minLength: 12)
            Toggle("共享", isOn: sharing)
                .toggleStyle(.switch).labelsHidden()
                .disabled(!model.running && !model.canStart)
                .help(model.running ? "暂停共享（⌃⌥Esc）" : "开始共享")
                .accessibilityLabel("共享键盘和指针")
        }
    }

    private func summary(_ mode: Mode) -> String {
        switch mode {
        case .follow: return "键盘跟随最近一次点击的 Mac"
        case .local: return "本机输入只控制本机"
        case .keyboard: return "本机键盘控制\(model.peer)"
        case .both: return "本机键盘和指针控制\(model.peer)"
        case .pointer: return "本机指针控制\(model.peer)"
        }
    }

    // MARK: 控制

    @ViewBuilder private var controls: some View {
        Section {
            Picker("控制模式", selection: Binding(get: { model.input.route.mode }, set: { model.input.choose($0) })) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .disabled(!model.online)
            .help(model.online ? summary(model.input.route.mode) : "连接后可选择，每次连接默认智能跟随")
            Toggle("推过屏幕边缘切换到另一台", isOn: $model.edges)
                .help("关闭后只能用上方图标或快捷键切换指针")
        }
        Section("穿屏") {
            Toggle("显示方向提示", isOn: $model.crossHints)
            Picker("另一台上的光标", selection: $model.cursorStyle) {
                ForEach(CursorStyle.allCases) { Text($0.title).tag($0) }
            }
        }
        Section {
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
            LabeledContent("暂停共享", value: "⌃⌥Esc")
        } header: {
            HStack {
                Text("快捷键")
                Spacer()
                Menu("预设") {
                    Button("全部设为无") { model.shortcuts = Shortcuts() }
                    Button("建议组合 ⌃⌥K / T / A / S") { model.shortcuts = Shortcuts(Shortcuts.suggested) }
                }
                .menuStyle(.borderlessButton).fixedSize().font(.callout)
            }
        }
    }

    // MARK: 手势

    @ViewBuilder private var gestures: some View {
        Section {
            Toggle("转发触控板手势", isOn: $model.gestures)
            LabeledContent("状态", value: model.gestureInfo)
        } footer: {
            Text("指针在另一台 Mac 上时，手势在那台执行。").foregroundStyle(.secondary)
        }
        Group {
            Section {
                Picker("捏合缩放", selection: $model.stepZoom) {
                    Text("原生连续").tag(false)
                    Text("分级 ⌘+ / ⌘−").tag(true)
                }
                Toggle("反转左右切换桌面", isOn: $model.reversed)
            }
            Section("跟随本机「触控板」设置") {
                ForEach(Array(model.input.gestureMap.summary.enumerated()), id: \.offset) { _, row in
                    LabeledContent(row.0, value: row.1)
                }
            }
        }
        .disabled(!model.gestures)
        .onAppear {
            model.input.gestureMap = GestureMap.current()
            model.objectWillChange.send()
        }
    }

    // MARK: 通用

    @ViewBuilder private var general: some View {
        Section {
            Toggle(
                "登录时打开",
                isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
            Toggle("自动连接已配对的 Mac", isOn: $model.autoConnect)
                .help("启动、唤醒或解锁后自动开始共享；手动暂停后保持暂停")
            Toggle("共享剪贴板", isOn: $model.shareClipboard)
                .help("文字、图片和小文件自动同步。超过 16 MiB 的文件在对端按 ⌘V 后开始传输。锁屏时停止同步。")
            if model.shareClipboard {
                LabeledContent("剪贴板", value: model.transport == .bluetooth ? "需要局域网或 Wi-Fi 直连" : model.clipboardStatus)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("息屏后可被另一台唤醒", isOn: $model.stayAwake)
                .help("连接期间阻止这台 Mac 自动进入系统睡眠，屏幕仍会按时关闭。把指针移过来即可点亮屏幕；锁屏时可直接用另一台的键盘输入密码。")
        } footer: {
            if !model.loginNote.isEmpty { Text(model.loginNote).foregroundStyle(.orange) }
        }
        Section {
            Picker("连接通道", selection: $model.transport) {
                ForEach(Transport.allCases) { Text($0.rawValue).tag($0) }
            }
            .disabled(model.running)
            .help(model.running ? "暂停共享后可修改" : "自动：局域网、Wi-Fi 直连与蓝牙互为备份")
            if model.transport == .auto {
                Toggle("始终保持 Wi-Fi 直连", isOn: $model.directAlways)
                    .help("开启：Wi-Fi 直连（AWDL）与局域网同时发送，任一路先到即用，网络波动时更稳。关闭：直连仅在局域网断开时启用，Wi-Fi 跳信道更少，网络安静时延迟更低。")
            }
            if !model.mini && model.transport != .bluetooth {
                TextField("mini 地址", text: $model.host, prompt: Text("自动发现"))
                    .disabled(model.running)
            }
            LabeledContent("配对") {
                HStack(spacing: 10) {
                    Text(model.peer).foregroundStyle(.secondary)
                    Button("重置…") { model.confirming = true }
                }
            }
        }
        Section {
            Button("退出 MacBridge", role: .destructive) { NSApp.terminate(nil) }
                .buttonStyle(.link)
        }
    }
}

// MARK: - Setup

private struct Setup: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().interpolation(.high).frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                Text("设置 MacBridge").font(.title2.weight(.semibold))
                Text("让两台 Mac 共用一套键盘和触控板").foregroundStyle(.secondary)
            }
            .padding(.top, 34).padding(.bottom, 6)
            Form {
                Section {
                    permission("辅助功能", "用于控制键盘和指针", model.access, true)
                    permission("输入监控", "用于读取本机按键和触控板", model.monitor, false)
                } header: {
                    step(1, "授权", done: model.access && model.monitor)
                }
                Section {
                    pairing
                } header: {
                    step(2, "配对", done: model.saved ? !model.needsKeychain : PairKey(model.code) != nil)
                }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden)
            Button {
                model.start()
            } label: {
                Text("开始共享").frame(width: 200)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .disabled(!model.canStart)
            .padding(.bottom, 24)
        }
    }

    private func step(_ number: Int, _ title: String, done: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                .foregroundStyle(done ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
            Text(title)
        }
    }

    private func permission(_ title: String, _ detail: String, _ granted: Bool, _ ax: Bool) -> some View {
        LabeledContent {
            if granted {
                Image(systemName: "checkmark").foregroundStyle(.green).accessibilityLabel("已允许")
            } else {
                Button("去授权…") { model.request(ax) }
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }

    @ViewBuilder private var pairing: some View {
        if model.saved {
            LabeledContent("无法读取钥匙串中的配对码") {
                HStack {
                    Button("重试") { model.reloadPairing() }
                    Button("重置…") { model.confirming = true }
                }
            }
        } else {
            Picker("这台是", selection: $model.mini) {
                Text("Mac mini").tag(true)
                Text("MacBook Air").tag(false)
            }
            .pickerStyle(.segmented)
            .onChange(of: model.mini) { _, mini in
                model.code = ""
                model.edge = mini ? .left : .right
                model.copied = false
            }
            if model.mini {
                if model.code.isEmpty {
                    LabeledContent("配对码") {
                        Button("生成") { model.code = PairKey().code }
                    }
                } else {
                    LabeledContent {
                        Button {
                            model.copyPairCode()
                        } label: {
                            Label(model.copied ? "已复制" : "复制", systemImage: model.copied ? "checkmark" : "doc.on.doc")
                        }
                    } label: {
                        Text(model.code).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        Text("在 Air 上输入此码。请勿发给他人。")
                    }
                }
            } else {
                SecureField("配对码", text: $model.code, prompt: Text("粘贴 mini 上生成的配对码"))
                if !model.code.isEmpty && PairKey(model.code) == nil {
                    Text("需要 32 位十六进制字符").font(.callout).foregroundStyle(.orange)
                }
            }
        }
    }
}
