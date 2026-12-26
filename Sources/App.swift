import Cocoa
import SwiftUI

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
    private let model = Model()
    private var item: NSStatusItem!
    private var window: NSWindow!
    private var icon: StatusIcon?
    private var searching: Timer?
    private var phase = 0
    func applicationDidFinishLaunching(_ notification: Notification) {
        let bar = NSMenu()
        let edit = NSMenu(title: "编辑")
        for (title, action, key) in [
            ("剪切", "cut:", "x"), ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a"),
        ] {
            edit.addItem(withTitle: title, action: Selector(action), keyEquivalent: key)
        }
        bar.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = bar
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        model.redraw = { [weak self] in self?.redraw() }
        redraw()
        window = NSWindow(contentViewController: NSHostingController(rootView: Panel(model: model)))
        window.title = "MacBridge"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.setContentSize(.init(width: 520, height: 640))
        window.contentMinSize = .init(width: 500, height: 560)
        window.center()
        // A ready setup that connects by itself starts quietly in the menu bar
        // (for example at login). Otherwise open the window to finish setup.
        if !(model.saved && model.access && model.monitor && model.autoConnect) { show() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        model.pause()
        // Releases held input and restores an enlarged pointer.
        model.input.stop()
    }
    func redraw() {
        guard let button = item?.button else { return }
        let route = model.input.route
        let link: StatusIcon.Link
        let state: String
        if !model.running {
            link = .paused
            state = "已暂停"
        } else if !model.online {
            link = .searching(phase)
            state = "正在寻找 \(model.peer)"
        } else if route.pointerAway || route.keyboardAway {
            link = .toPeer
            state = "\(model.local) 正在控制 \(model.peer)"
        } else if model.input.remoteIn {
            link = .fromPeer
            state = "\(model.peer) 正在控制 \(model.local)"
        } else {
            link = .idle
            state = "已连接 \(model.peer) · 正在使用 \(model.local)"
        }
        let next = StatusIcon(
            localLaptop: !model.mini, edge: model.edge, link: link,
            pointerOnPeer: model.online && route.pointerAway, keysOnPeer: model.online && route.keyboardAway)
        if next != icon {
            icon = next
            button.image = next.image()
            button.image?.accessibilityDescription = "MacBridge：" + state
        }
        button.title = ""
        var tip = "MacBridge · " + state
        if model.online && link != .fromPeer {
            tip += "\n键盘 → \(model.keys)\n指针 → \(model.pointer)"
        } else if !model.online {
            tip += "\n" + model.message
        }
        button.toolTip = tip
        let blink = model.running && !model.online
        if blink && searching == nil {
            let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.phase += 1
                self.redraw()
            }
            RunLoop.main.add(timer, forMode: .common)
            searching = timer
        } else if !blink, let timer = searching {
            timer.invalidate()
            searching = nil
        }
    }
    static func routeSummary(peer: String, keys: Bool, pointer: Bool, incoming: Bool, connection: String) -> String {
        let direction: String
        switch (keys, pointer) {
        case (true, true): direction = "本机 → " + peer
        case (false, false): direction = incoming ? peer + " → 本机" : "已连接 " + peer
        case (true, false): direction = "键盘 → " + peer + " · 指针 → 本机"
        case (false, true): direction = "键盘 → 本机 · 指针 → " + peer
        }
        let prefix = "已连接 · "
        return connection.hasPrefix(prefix) ? direction + " · " + connection.dropFirst(prefix.count) : direction
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ text: String, _ selector: Selector? = nil, symbol: String? = nil) -> NSMenuItem {
            let row = menu.addItem(withTitle: text, action: selector, keyEquivalent: "")
            row.target = self
            if let symbol { row.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            return row
        }
        let open = add("打开 MacBridge…", #selector(show), symbol: "macwindow")
        let route = model.input.route
        let summary = model.online
            ? Self.routeSummary(peer: model.peer, keys: route.keyboardAway, pointer: route.pointerAway,
                incoming: model.input.remoteIn, connection: model.message)
            : model.message
        if #available(macOS 14.4, *) {
            open.subtitle = summary
        } else {
            menu.insertItem(.sectionHeader(title: summary), at: 0)
        }
        open.setAccessibilityHelp(summary)
        menu.addItem(.separator())
        if model.online {
            let modes = NSMenu(title: "控制模式")
            let parent = add("控制模式 · " + route.mode.rawValue, symbol: "switch.2")
            parent.submenu = modes
            for (index, mode) in Mode.allCases.enumerated() {
                let row = modes.addItem(withTitle: mode.rawValue, action: #selector(choose(_:)), keyEquivalent: "")
                row.target = self
                row.tag = index
                row.state = route.mode == mode ? .on : .off
            }
        }
        if model.canWakePeer {
            _ = add("唤醒 \(model.peer)", #selector(wake), symbol: "power")
        }
        if model.running {
            let row = add("暂停共享", #selector(pause), symbol: "pause.circle")
            row.keyEquivalent = "\u{1b}"
            row.keyEquivalentModifierMask = [.control, .option]
        } else if model.saved && model.canStart {
            _ = add("开始共享", #selector(start), symbol: "play.circle")
        }
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        let quit = add("退出 MacBridge", #selector(quit))
        quit.keyEquivalent = "q"
    }
    @objc private func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    @objc private func pause() { model.userPause() }
    @objc private func start() { model.start() }
    @objc private func wake() { model.wakePeer() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func choose(_ sender: NSMenuItem) { model.input.choose(Mode.allCases[sender.tag]) }
}
