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
        // Choose the first page once at launch; live state changes never switch pages.
        if model.saved && model.access && model.monitor { model.tab = 1 }
        window = NSWindow(contentViewController: NSHostingController(rootView: Panel(model: model)))
        window.title = "MacBridge"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.setContentSize(.init(width: 580, height: 720))
        window.contentMinSize = .init(width: 560, height: 660)
        window.center()
        show()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) { model.pause() }
    func redraw() {
        let button = item?.button
        let symbol =
            model.online
            ? (model.input.route.keyboardAway ? "keyboard.fill" : "keyboard") : "keyboard.badge.ellipsis"
        button?.image =
            NSImage(systemSymbolName: symbol, accessibilityDescription: "MacBridge")
            ?? NSImage(systemSymbolName: "keyboard", accessibilityDescription: "MacBridge")
        button?.title =
            model.online
            ? (model.input.route.keyboardAway ? " ↗" : "") + (model.input.route.pointerAway ? " ⇢" : "") : ""
        button?.toolTip = "MacBridge · \(model.message)\n键盘 → \(model.keys)\n指针 → \(model.pointer)"
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ text: String, _ selector: Selector? = nil, symbol: String? = nil) -> NSMenuItem {
            let row = menu.addItem(withTitle: text, action: selector, keyEquivalent: "")
            row.target = self
            if let symbol { row.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            return row
        }
        let head = add("MacBridge · " + model.message)
        head.attributedTitle = NSAttributedString(
            string: head.title,
            attributes: [.font: NSFont.menuFont(ofSize: 0).bold, .foregroundColor: NSColor.labelColor])
        if model.online {
            _ = add("键盘 → " + model.keys, symbol: model.input.route.keyboardAway ? "keyboard.fill" : "keyboard")
            _ = add(
                "指针 → " + model.pointer,
                symbol: model.input.route.pointerAway ? "cursorarrow.motionlines" : "cursorarrow")
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "控制模式"))
            for (index, mode) in Mode.allCases.enumerated() {
                let row = add(mode.rawValue, #selector(choose(_:)))
                row.tag = index
                row.state = model.input.route.mode == mode ? .on : .off
            }
        }
        menu.addItem(.separator())
        if model.running {
            let row = add("暂停共享", #selector(pause), symbol: "pause.circle")
            row.keyEquivalent = "\u{1b}"
            row.keyEquivalentModifierMask = [.control, .option]
        } else if model.saved && model.canStart {
            _ = add("开始共享", #selector(start), symbol: "play.circle")
        }
        _ = add("打开 MacBridge…", #selector(show), symbol: "macwindow")
        menu.addItem(.separator())
        let quit = add("退出 MacBridge", #selector(quit))
        quit.keyEquivalent = "q"
    }
    @objc private func show() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    @objc private func pause() { model.pause() }
    @objc private func start() { model.start() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func choose(_ sender: NSMenuItem) { model.input.choose(Mode.allCases[sender.tag]) }
}

extension NSFont {
    fileprivate var bold: NSFont { NSFontManager.shared.convert(self, toHaveTrait: .boldFontMask) }
}
