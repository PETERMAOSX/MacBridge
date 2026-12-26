import Carbon
import ServiceManagement
import Security
import SwiftUI

// The pairing code lives in a file only this user can read. The login keychain
// ties access to each build's code hash when there is no Apple team ID, so every
// update asked for the login password again. The keychain copy is read once to
// migrate, then removed.
enum Vault {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.MacBridge.pair.v1", kSecAttrAccount as String: "trusted-peer",
    ]
    private static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MacBridge", isDirectory: true)
    }
    private static var file: URL { folder.appendingPathComponent("pairing.key") }
    static func load() -> PairKey? {
        if let data = try? Data(contentsOf: file) {
            return String(data: data, encoding: .utf8).flatMap { PairKey($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data, let code = String(data: data, encoding: .utf8), let key = PairKey(code)
        else { return nil }
        if write(key) { SecItemDelete(query as CFDictionary) }
        return key
    }
    static func save(_ key: PairKey) -> Bool { write(key) }
    private static func write(_ key: PairKey) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let temp = folder.appendingPathComponent(".pairing.\(UUID().uuidString)")
            guard fm.createFile(atPath: temp.path, contents: Data(key.code.utf8), attributes: [.posixPermissions: 0o600])
            else { return false }
            if fm.fileExists(atPath: file.path) {
                _ = try fm.replaceItemAt(file, withItemAt: temp)
            } else {
                try fm.moveItem(at: temp, to: file)
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return true
        } catch {
            return false
        }
    }
    static func remove() -> Bool {
        let result = SecItemDelete(query as CFDictionary)
        let fileGone = (try? FileManager.default.removeItem(at: file)) != nil || !FileManager.default.fileExists(atPath: file.path)
        return fileGone && (result == errSecSuccess || result == errSecItemNotFound)
    }
}

final class Model: ObservableObject {
    @Published var shortcuts = Shortcuts(UserDefaults.standard.array(forKey: "hotkeys.v2") as? [Int]) {
        didSet {
            input.shortcuts = shortcuts
            defaults.set(shortcuts.codes, forKey: "hotkeys.v2")
        }
    }
    @Published var directInfo = "共享开始后检测"
    @Published var lanInfo = "共享开始后检测"
    @Published var radioInfo = "共享开始后检测"
    @Published var gestureInfo = "指针切到对端后启用"
    @Published var transport = Transport(rawValue: UserDefaults.standard.string(forKey: "transport") ?? "") ?? .auto
    {
        didSet { defaults.set(transport.rawValue, forKey: "transport") }
    }
    @Published var directAlways = UserDefaults.standard.object(forKey: "directAlways") as? Bool ?? true {
        didSet {
            defaults.set(directAlways, forKey: "directAlways")
            link.directAlways = directAlways
        }
    }
    @Published var gestures = UserDefaults.standard.object(forKey: "gestures") as? Bool ?? true {
        didSet {
            input.gesturesEnabled = gestures
            defaults.set(gestures, forKey: "gestures")
        }
    }
    @Published var stepZoom = UserDefaults.standard.bool(forKey: "stepZoom") {
        didSet {
            input.stepZoom = stepZoom
            defaults.set(stepZoom, forKey: "stepZoom")
        }
    }
    @Published var reversed = UserDefaults.standard.bool(forKey: "reversed") {
        didSet {
            input.reversed = reversed
            defaults.set(reversed, forKey: "reversed")
        }
    }
    @Published var crossHints = UserDefaults.standard.object(forKey: "crossHints") as? Bool ?? true {
        didSet { defaults.set(crossHints, forKey: "crossHints") }
    }
    @Published var cursorStyle =
        CursorStyle(rawValue: UserDefaults.standard.string(forKey: "cursorStyle") ?? "") ?? .hide
    {
        didSet { defaults.set(cursorStyle.rawValue, forKey: "cursorStyle") }
    }
    private let veil = CursorVeil()
    private let hint = CrossingHint()
    private func handle(_ handoff: Handoff) {
        switch handoff {
        case .leaving(let point, let edge):
            veil.engage(at: point, style: cursorStyle)
            guard crossHints else { return }
            if edge == 0 {
                hint.show(at: point, edge: 0, leftName: "指针", rightName: peer, towardRight: true, arriving: true)
            } else {
                hint.show(
                    at: point, edge: edge, leftName: local, rightName: peer, towardRight: edge > 0,
                    arriving: false)
            }
        case .arriving(let point, let edge):
            guard crossHints else { return }
            hint.show(
                at: point, edge: edge, leftName: edge == 1 ? local : peer, rightName: edge == 1 ? peer : local, towardRight: edge < 0,
                arriving: true)
        case .home:
            veil.release()
        }
    }
    @Published var confirming = false
    @Published var copied = false
    @Published var tab = 0
    private let defaults = UserDefaults.standard
    let link = Link()
    lazy var input = Input(link)
    var redraw: () -> Void = {}
    @Published var mini: Bool
    @Published var host: String
    @Published var code = ""
    @Published var saved = false
    @Published var message = "尚未配对"
    @Published var online = false
    @Published var running = false
    @Published var rtt = ""
    @Published var lastDrop = ""
    @Published var drops = 0
    private var recentRTTs = [Double]()
    var recentLatency: String {
        let values = recentRTTs.sorted()
        guard let last = values.last else { return "等待采样" }
        return String(format: "中位 %.1f ms · 峰值 %.1f ms", values[values.count / 2], last)
    }
    @Published var access = false
    @Published var monitor = false
    @Published var edges: Bool {
        didSet {
            input.edges = edges
            defaults.set(edges, forKey: "edges")
        }
    }
    @Published var edge: PeerEdge {
        didSet {
            input.edge = edge
            defaults.set(edge.rawValue, forKey: "peerEdge")
            guard !adopting else { return }
            // The most recent choice on either Mac wins; the peer mirrors it.
            edgeStamp = Date().timeIntervalSince1970
            defaults.set(edgeStamp, forKey: "peerEdgeChanged")
            if online { link.send(.layout(edge.rawValue, edgeStamp)) }
            redraw()
        }
    }
    // MARK: Startup

    @Published private(set) var launchAtLogin = false
    @Published private(set) var loginNote = ""
    func setLaunchAtLogin(_ on: Bool) {
        let service = SMAppService.mainApp
        do {
            if on {
                if service.status != .enabled { try service.register() }
            } else if service.status == .enabled {
                try service.unregister()
            }
        } catch {
            loginNote = on ? "无法加入登录项：\(error.localizedDescription)" : "无法移除登录项"
        }
        refreshLoginItem()
    }
    func refreshLoginItem() {
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled || status == .requiresApproval
        if status == .requiresApproval {
            loginNote = "请在「系统设置 › 通用 › 登录项」中允许 MacBridge。"
        } else if status == .enabled {
            loginNote = ""
        }
    }
    // Start sharing by itself once permissions and the saved pairing are available.
    // A manual pause holds until the user starts again or the app relaunches.
    @Published var autoConnect = UserDefaults.standard.object(forKey: "autoConnect") as? Bool ?? true {
        didSet {
            defaults.set(autoConnect, forKey: "autoConnect")
            if autoConnect { heldByUser = false }
            check()
        }
    }
    private var heldByUser = false
    // Keep this Mac out of idle system sleep while connected, so the other Mac can wake
    // its display. The display itself still sleeps on schedule.
    @Published var stayAwake = UserDefaults.standard.object(forKey: "stayAwake") as? Bool ?? true {
        didSet {
            defaults.set(stayAwake, forKey: "stayAwake")
            if online { holdActivity() }
        }
    }
    private func holdActivity() {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = ProcessInfo.processInfo.beginActivity(
            options: stayAwake ? .userInitiated : .userInitiatedAllowingIdleSystemSleep,
            reason: "MacBridge 正在共享键盘与指针")
    }
    // The other Mac's hardware addresses, learned while connected, for Wake-on-LAN.
    @Published private(set) var peerHardware = UserDefaults.standard.stringArray(forKey: "peerHardware") ?? []
    private var lastWake = Date.distantPast
    var canWakePeer: Bool { running && saved && !online && !peerHardware.isEmpty }
    func wakePeer() {
        guard canWakePeer else { return }
        lastWake = Date()
        Wake.send(to: peerHardware)
        message = "已向 \(peer) 发送唤醒信号"
    }
    // Pushing the pointer at the seam while the other Mac is unreachable wakes it.
    private func pushed(_ event: CGEvent) {
        guard canWakePeer, edges, Date().timeIntervalSince(lastWake) > 8 else { return }
        let dx = event.getDoubleValueField(.mouseEventDeltaX)
        let dy = event.getDoubleValueField(.mouseEventDeltaY)
        guard input.atSeam(event.location, dx: dx, dy: dy) else { return }
        wakePeer()
        if crossHints {
            hint.show(
                at: event.location, edge: edge.rawValue, leftName: local, rightName: peer,
                towardRight: edge.positive, arriving: false)
        }
    }
    func userPause() {
        heldByUser = true
        pause()
    }

    private var edgeStamp = UserDefaults.standard.double(forKey: "peerEdgeChanged")
    private var adopting = false
    private func adoptLayout(_ theirs: Int, _ stamp: Double) {
        guard stamp > edgeStamp, PeerEdge(rawValue: theirs) != nil, let mine = PeerEdge(rawValue: -theirs) else { return }
        adopting = true
        edge = mine
        adopting = false
        edgeStamp = stamp
        defaults.set(stamp, forKey: "peerEdgeChanged")
    }
    // Bind automatic completion to the exact Finder window and directory that
    // received Cmd-V. If either changes, leave the completed URLs for manual paste.
    private struct PasteTarget {
        let window: AXUIElement
        let directory: String
        static func current() -> PasteTarget? {
            guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.apple.finder" else { return nil }
            let finder = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(finder, 0.15)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(finder, kAXFocusedWindowAttribute as CFString, &value) == .success,
                let element = value, CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
            let window = element as! AXUIElement
            guard AXUIElementCopyAttributeValue(window, kAXDocumentAttribute as CFString, &value) == .success,
                let directory = value as? String, directory.hasPrefix("file:") else { return nil }
            return PasteTarget(window: window, directory: directory)
        }
    }
    private var pasteTarget: (UUID, PasteTarget)?
    private let clipboard = ClipboardBridge()
    @Published var clipboardStatus = "未连接"
    @Published var shareClipboard = UserDefaults.standard.bool(forKey: "shareClipboard") {
        didSet {
            defaults.set(shareClipboard, forKey: "shareClipboard")
            updateClipboard()
        }
    }
    private func updateClipboard() {
        guard running, shareClipboard, !input.screenLocked, !asleep, !inactive, let secret,
            transport != .bluetooth else { clipboard.stop(); return }
        guard online else { clipboard.stop(preserve: true); return }
        clipboard.updateRoute(path: transport == .auto ? link.clipboardDirectPath : nil,
            lanOnline: link.clipboardLANOnline)
        clipboard.start(secret, server: mini, host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            direct: transport == .auto)
    }
    private var secret: PairKey?
    private var locked = false
    private var asleep = false
    private var inactive = false
    private var networking = false
    private var activity: NSObjectProtocol?
    var peer: String { mini ? "MacBook Air" : "Mac mini" }
    var local: String { mini ? "Mac mini" : "MacBook Air" }
    var keys: String { online && input.route.keyboardAway ? peer : local }
    var pointer: String { online && input.route.pointerAway ? peer : local }
    var needsKeychain: Bool { saved && secret == nil }
    func reloadPairing() {
        guard !running, saved else { return }
        secret = Vault.load()
        message = secret == nil ? "未获钥匙串访问权限，请重试" : "配对码已保存"
    }
    var canStart: Bool { access && monitor && (saved ? secret != nil : PairKey(code) != nil) }
    init() {
        let role = defaults.object(forKey: "mini") as? Bool ?? !Self.isLaptop()
        mini = role
        host = defaults.string(forKey: "host") ?? ""
        edges = defaults.object(forKey: "edges") as? Bool ?? true
        let legacyRight = defaults.object(forKey: "right") as? Bool ?? !role
        edge = PeerEdge(rawValue: defaults.integer(forKey: "peerEdge")) ?? (legacyRight ? .right : .left)
        // A placement chosen before sync existed still beats an untouched default.
        if edgeStamp == 0 && defaults.object(forKey: "peerEdge") != nil {
            edgeStamp = 1
            defaults.set(edgeStamp, forKey: "peerEdgeChanged")
        }
        input.shortcuts = shortcuts
        input.edges = edges
        input.edge = edge
        input.layoutReceived = { [weak self] edge, stamp in self?.adoptLayout(edge, stamp) }
        input.hardwareReceived = { [weak self] list in
            DispatchQueue.main.async {
                guard let self else { return }
                let valid = Array(list.filter { Wake.magicPacket($0) != nil }.prefix(8))
                guard !valid.isEmpty, valid != self.peerHardware else { return }
                self.peerHardware = valid
                self.defaults.set(valid, forKey: "peerHardware")
            }
        }
        NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            if let cg = event.cgEvent { self?.pushed(cg) }
        }
        input.onActivity = { [weak self] in self?.clipboard.prioritizeInput() }
        input.requestFilePaste = { [weak self] in self?.clipboard.requestPaste() ?? false }
        clipboard.onDemand = { [weak self] id in
            guard let self, self.pasteTarget?.0 != id else { return }
            self.pasteTarget = nil
            DispatchQueue.main.async {
                if let target = PasteTarget.current() { self.pasteTarget = (id, target) }
            }
        }
        clipboard.onCompletion = { [weak self] id, version in
            guard let self, let (expected, target) = self.pasteTarget, expected == id else { return }
            self.pasteTarget = nil
            guard let current = PasteTarget.current(), CFEqual(current.window, target.window),
                current.directory == target.directory, NSPasteboard.general.changeCount == version,
                self.online, self.shareClipboard, !self.locked else { return }
            self.input.finishFilePaste()
        }
        clipboard.status = { [weak self] in self?.clipboardStatus = $0 }
        link.directStatus = { [weak self] in if self?.directInfo != $0 { self?.directInfo = $0 } }
        link.lanStatus = { [weak self] in self?.lanInfo = $0 }
        link.radioStatus = { [weak self] in self?.radioInfo = $0 }
        input.gestureStatus = { [weak self] in self?.gestureInfo = $0 }
        input.gesturesEnabled = gestures
        input.stepZoom = stepZoom
        input.reversed = reversed
        // Leave the event tap callback first; FIFO keeps leave/home ordered.
        input.handoff = { [weak self] handoff in DispatchQueue.main.async { self?.handle(handoff) } }
        if defaults.bool(forKey: "saved") {
            secret = Vault.load()
            saved = true
            message = secret != nil ? "配对码已保存" : "无法读取钥匙串，请重试"
        }
        link.status = { [weak self] msg in
            self?.message = msg
            self?.redraw()
        }
        link.interruption = { [weak self] reason in
            guard let self else { return }
            self.drops += 1
            self.lastDrop = Date().formatted(date: .omitted, time: .standard) + " · " + reason
        }
        link.latency = { [weak self] t in
            guard let self else { return }
            if self.recentRTTs.count >= 120 { self.recentRTTs.removeFirst() }
            self.recentRTTs.append(t)
            self.rtt = String(format: "%.1f ms", t)
        }
        link.changed = { [weak self] connected in
            guard let self else { return }
            if let activity = self.activity {
                ProcessInfo.processInfo.endActivity(activity)
                self.activity = nil
            }
            if connected {
                guard self.input.start(mini: self.mini) else {
                    self.userPause()
                    self.message = "无法接管输入，请检查权限后重启应用"
                    return
                }
                self.holdActivity()
                self.input.refreshScreens()
                self.link.send(.hardware(Wake.localHardware()))
                self.link.send(.layout(self.edge.rawValue, self.edgeStamp))
            } else {
                self.input.stop()
                self.recentRTTs.removeAll()
                self.rtt = ""
            }
            self.online = connected
            self.updateClipboard()
            self.redraw()
        }
        link.received = { [weak self] p in self?.input.receive(p) }
        input.updated = { [weak self] in
            self?.objectWillChange.send()
            self?.redraw()
        }
        input.emergency = { [weak self] in self?.userPause() }
        // Both options default to on. Register the login item once; afterwards the
        // system setting is the source of truth.
        if !defaults.bool(forKey: "loginItemInitialized") {
            defaults.set(true, forKey: "loginItemInitialized")
            setLaunchAtLogin(true)
        } else {
            refreshLoginItem()
        }
        let center = NSWorkspace.shared.notificationCenter
        func observe(_ name: NSNotification.Name, _ update: @escaping (Model) -> Void) {
            _ = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                update(self)
                self.check()
            }
        }
        observe(NSWorkspace.willSleepNotification) { $0.asleep = true }
        observe(NSWorkspace.didWakeNotification) { $0.asleep = false }
        observe(NSWorkspace.sessionDidResignActiveNotification) { $0.inactive = true }
        observe(NSWorkspace.sessionDidBecomeActiveNotification) { $0.inactive = false }
        for (name, flag) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            _ = DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main)
            { [weak self] _ in
                self?.locked = flag
                self?.check()
            }
        }
        _ = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.input.refreshScreens() }
        check()
        RunLoop.main.add(
            Timer(timeInterval: 0.75, repeats: true) { [weak self] _ in self?.check() }, forMode: .common)
    }
    private static func isLaptop() -> Bool {
        let registry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard registry != 0 else { return false }
        defer { IOObjectRelease(registry) }
        let installed = IORegistryEntryCreateCFProperty(
            registry, "BatteryInstalled" as CFString, kCFAllocatorDefault, 0)
        return installed?.takeRetainedValue() as? Bool ?? false
    }
    private func check() {
        let a = AXIsProcessTrusted()
        let m = CGPreflightListenEventAccess()
        if access != a { access = a }
        if monitor != m { monitor = m }
        input.refreshScreens()
        if autoConnect, !running, !heldByUser, saved, canStart { start() }
        guard running, let secret else { return }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        // The lock screen no longer pauses sharing: the other Mac can wake this one and
        // type the password. System sleep and fast user switching still do.
        input.screenLocked = locked || session?["CGSSessionScreenIsLocked"] as? Bool == true
        let blocked = asleep || inactive || session?["kCGSSessionOnConsoleKey"] as? Bool == false
        if blocked || !a || !m {
            clipboard.stop()
            if networking {
                link.stop()
                networking = false
            }
            message = blocked ? "休眠或切换用户期间暂停" : "等待授权"
        } else if !networking {
            networking = true
            link.directAlways = directAlways
            link.start(
                secret, server: mini, host: host.trimmingCharacters(in: .whitespacesAndNewlines),
                transport: transport)
        } else if online {
            updateClipboard()
            input.checkHealth()
        }
    }
    func request(_ accessibility: Bool) {
        if accessibility {
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        } else {
            _ = CGRequestListenEventAccess()
        }
        let pane = accessibility ? "Accessibility" : "ListenEvent"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
    func copyPairCode() {
        guard mini, !saved, !code.isEmpty else { return }
        let board = NSPasteboard.general
        board.clearContents()
        copied = board.setString(code, forType: .string)
        let version = board.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            if board.changeCount == version { board.clearContents() }
            self?.copied = false
        }
    }
    func start() {
        guard !running, canStart else { return }
        if !saved {
            guard let key = PairKey(code), Vault.save(key) else {
                message = "无法保存到钥匙串，请重置配对后重试"
                return
            }
            secret = key
            copied = false
            code = ""
            defaults.set(mini, forKey: "mini")
            defaults.set(true, forKey: "saved")
            saved = true
        }
        defaults.set(host, forKey: "host")
        heldByUser = false
        running = true
        check()
        redraw()
    }
    func pause() {
        clipboard.stop()
        running = false
        networking = false
        link.stop()
        radioInfo = "共享开始后检测"
        directInfo = "共享开始后检测"
        lanInfo = "共享开始后检测"
        redraw()
    }
    func forget() {
        pause()
        guard Vault.remove() else {
            message = "钥匙串删除失败"
            return
        }
        defaults.removeObject(forKey: "saved")
        secret = nil
        saved = false
        code = ""
        message = "配对已重置"
    }
}
