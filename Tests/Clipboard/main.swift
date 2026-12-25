import AppKit
import Network

// Test two private pasteboards. Optional "server" / "client <host>" runs on two Macs.
let args = CommandLine.arguments
let both = args.count == 1
let server = both || args[1] == "server"
let key = both ? PairKey() : PairKey(readLine()!)!
let a = NSPasteboard.withUniqueName()
let b = NSPasteboard.withUniqueName()
let left = ClipboardBridge(board: a, port: 49382)
let right = ClipboardBridge(board: b, port: 49382)
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { a.releaseGlobally(); b.releaseGlobally(); try? fm.removeItem(at: root) }
func wait(_ name: String, _ test: () -> Bool) {
    let deadline = Date().addingTimeInterval(20)
    while !test() {
        if Date() >= deadline { print("FAIL",name); exit(1) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    }
    print("PASS", name)
}
var ready = false
left.status = { print("L", $0); if $0 == "已连接" { ready = true } }
right.status = { print("R", $0) }
if server { left.start(key, server: true, host: "", direct: false) }
if both || !server { right.start(key, server: false, host: both ? "127.0.0.1" : args[2], direct: false) }
if server {
    wait("TLS") { ready }
    a.clearContents()
    a.setString("双向 🌉", forType: .string)
}
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let png = bitmap.representation(using: .png, properties: [:])!
if both || !server {
    wait("text") { b.string(forType: .string) == "双向 🌉" }
    b.clearContents()
    b.setData(png, forType: .png)
}
let payload = Data(repeating: 123, count: 2_000_000)
if server {
    wait("image") { bImage(a) }
    let folder = root.appendingPathComponent("文件夹")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try payload.write(to: folder.appendingPathComponent("data.bin"))
    let extra = root.appendingPathComponent("empty.txt")
    try Data().write(to: extra)
    a.clearContents()
    precondition(a.writeObjects([folder as NSURL, extra as NSURL]))
}
func bImage(_ board: NSPasteboard) -> Bool {
    guard let data = board.data(forType: .png) else { return false }
    return NSBitmapImageRep(data: data)?.pixelsWide == 2
}
if both || !server {
    wait("directory & multiple files") {
        guard let urls = b.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], urls.count == 2 else { return false }
        return (try? Data(contentsOf: urls[0].appendingPathComponent("data.bin"))) == payload && (try? Data(contentsOf: urls[1])) == Data()
    }
    if try Clip.read(b) != nil { fatalError("unexpected clipboard export") }
    b.clearContents()
    b.setString("done", forType: .string)
    RunLoop.main.run(until: Date().addingTimeInterval(1))
}
if server { wait("return") { a.string(forType: .string) == "done" } }
left.stop()
right.stop()
a.clearContents()
a.setString("test", forType: .string)
a.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
if try Clip.read(a) != nil { fatalError("unexpected clipboard export") }
let bad = Clip(files: [.init(path: [".."], data: Data())])
do { _ = try bad.prepare(in: root.appendingPathComponent("bad")); fatalError("path traversal") } catch {}
print("PASS sensitive exclusion and invalid path")
