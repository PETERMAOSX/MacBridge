import Carbon
import Security
import SwiftUI

enum Vault {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.MacBridge.pair.v1", kSecAttrAccount as String: "trusted-peer",
    ]
    static func load() -> PairKey? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
            let data = item as? Data, let code = String(data: data, encoding: .utf8)
        else { return nil }
        return PairKey(code)
    }
    static func save(_ key: PairKey) -> Bool {
        var q = query
        q[kSecValueData as String] = Data(key.code.utf8)
        q[kSecAttrLabel as String] = "MacBridge 双向控制配对" as String
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
    static func remove() -> Bool {
        let result = SecItemDelete(query as CFDictionary)
        return result == errSecSuccess || result == errSecItemNotFound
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
        // The peer sits on the right when `right` is set; names follow that layout.
        let leftName = right ? local : peer
        let rightName = right ? peer : local
        switch handoff {
        case .leaving(let point, let edge):
            veil.engage(at: point, style: cursorStyle)
            guard crossHints else { return }
            if edge == 0 {
                hint.show(at: point, edge: 0, leftName: "指针", rightName: peer, towardRight: true, arriving: true)
            } else {
                hint.show(
                    at: point, edge: edge, leftName: leftName, rightName: rightName, towardRight: edge > 0,
                    arriving: false)
            }
        case .arriving(let point, let edge):
            guard crossHints else { return }
            hint.show(
                at: point, edge: edge, leftName: leftName, rightName: rightName, towardRight: edge < 0,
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
    @Published var right: Bool {
        didSet {
            input.right = right
            defaults.set(right, forKey: "right")
        }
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
        right = defaults.object(forKey: "right") as? Bool ?? !role
        input.shortcuts = shortcuts
        input.edges = edges
        input.right = right
        link.directStatus = { [weak self] in self?.directInfo = $0 }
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
                    self.pause()
                    self.message = "无法接管输入，请检查权限后重启应用"
                    return
                }
                self.activity = ProcessInfo.processInfo.beginActivity(
                    options: .userInitiatedAllowingIdleSystemSleep, reason: "MacBridge 正在共享键盘与指针")
            } else {
                self.input.stop()
                self.recentRTTs.removeAll()
                self.rtt = ""
            }
            self.online = connected
            self.redraw()
        }
        link.received = { [weak self] p in self?.input.receive(p) }
        input.updated = { [weak self] in
            self?.objectWillChange.send()
            self?.redraw()
        }
        input.emergency = { [weak self] in self?.pause() }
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
        guard running, let secret else { return }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let blocked =
            locked || asleep || inactive || session?["CGSSessionScreenIsLocked"] as? Bool == true
            || session?["kCGSSessionOnConsoleKey"] as? Bool == false || IsSecureEventInputEnabled()
        if blocked || !a || !m {
            if networking {
                link.stop()
                networking = false
            }
            message = blocked ? "锁屏或安全输入期间暂停" : "等待授权"
        } else if !networking {
            networking = true
            link.start(
                secret, server: mini, host: host.trimmingCharacters(in: .whitespacesAndNewlines),
                transport: transport)
        } else if online {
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
        running = true
        check()
        redraw()
    }
    func pause() {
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
