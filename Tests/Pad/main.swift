// Temporary joint test window. No global event tap and no text or key codes in output.
import Cocoa

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let peer = CommandLine.arguments.dropFirst().first ?? "Mac"
let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 520, height: 320), styleMask: [.titled, .closable], backing: .buffered,
    defer: false)
let statusLabel = NSTextField(labelWithString: "等待另一台 Mac 的输入")
var observed = Set<String>()
func check(_ event: NSEvent, _ label: String) {
    let bridged = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == 0x4d_4252_4944_4745
    let name = (bridged ? "跨机" : "本地") + label
    statusLabel.stringValue = "已收到 · " + name
    if observed.insert(name).inserted {
        print(name)
        fflush(stdout)
    }
}
final class Pad: NSTextView {
    override func mouseDown(with e: NSEvent) {
        check(e, "点击")
        super.mouseDown(with: e)
    }
    override func keyDown(with e: NSEvent) {
        check(e, "按键")
        super.keyDown(with: e)
    }
    override func magnify(with e: NSEvent) {
        check(e, "捏合")
        let size = min(52, max(12, (font?.pointSize ?? 22) * (1 + e.magnification)))
        font = .systemFont(ofSize: size)
    }
    override func scrollWheel(with e: NSEvent) { check(e, "滚动") }
}
let pad = Pad(frame: NSRect(x: 20, y: 54, width: 480, height: 172))
pad.isRichText = false
pad.allowsUndo = true
pad.font = .systemFont(ofSize: 22)
pad.textContainerInset = NSSize(width: 10, height: 12)
let header = NSTextField(labelWithString: "在这里点一下，再用另一台 Mac 的键盘输入")
header.font = .systemFont(ofSize: 19, weight: .semibold)
header.frame = NSRect(x: 20, y: 267, width: 480, height: 30)
let desc = NSTextField(labelWithString: "仅供测试，请勿输入敏感内容。捏合可调整字号，关闭窗口即清空。")
desc.frame = NSRect(x: 20, y: 234, width: 490, height: 26)
desc.textColor = .secondaryLabelColor
statusLabel.frame = NSRect(x: 20, y: 14, width: 480, height: 25)
window.title = "MacBridge 联测 · " + peer
for view in [header, desc, pad, statusLabel] as [NSView] { window.contentView?.addSubview(view) }
window.center()
window.isReleasedWhenClosed = false
_ = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) {
    _ in exit(0)
}
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(pad)
app.activate(ignoringOtherApps: true)
app.run()
