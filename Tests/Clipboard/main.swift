import AppKit
import Network

// Test two private pasteboards. Optional "server" / "client <host>" runs on two Macs.
let args = CommandLine.arguments
let both = args.count == 1
let listening = both || args[1] == "server"
let reverse = !both && ProcessInfo.processInfo.environment["MB_REVERSE"] == "1"
let direct = !both && ProcessInfo.processInfo.environment["MB_DIRECT"] == "1"
let server = reverse ? !listening : listening
let key = both ? PairKey() : PairKey(readLine()!)!
let a = NSPasteboard.withUniqueName()
let b = NSPasteboard.withUniqueName()
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
let left = ClipboardBridge(board: a, port: 38432, cacheDirectory: root.appendingPathComponent("left"))
let right = ClipboardBridge(board: b, port: 38432, cacheDirectory: root.appendingPathComponent("right"))
defer { a.releaseGlobally(); b.releaseGlobally(); try? fm.removeItem(at: root) }
func wait(_ name: String, _ test: () -> Bool) {
    let deadline = Date().addingTimeInterval(name.hasPrefix("stream") ? 300 : 45)
    while !test() {
        if Date() >= deadline { print("FAIL",name); exit(1) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    }
    print("PASS", name)
}
right.interruptOnce = true
setbuf(stdout, nil)
var ready = false
left.status = { print("L", $0); if $0 == (direct ? "已连接 · Wi-Fi 直连" : "已连接") { ready = true } }
right.status = { print("R", $0) }
if both { left.stallNextFile = true }
let listener = reverse ? right : left
let client = reverse ? left : right
let link = Link()
if direct {
    link.forceDirect = true
    link.start(key, server: listening, host: "127.0.0.1", transport: .auto)
    wait("AWDL input") { link.clipboardDirectPath != nil }
    client.updateRoute(path: link.clipboardDirectPath, lanOnline: false)
}
if listening { listener.start(key, server: true, host: "", direct: direct) }
if both || !listening { client.start(key, server: false, host: both || direct ? "127.0.0.1" : args[2], direct: direct) }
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
let payload = Data(repeating: 123, count: 12_000_000)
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
    RunLoop.main.run(until: Date().addingTimeInterval(0.35)) // delayed file URL publication
    let returning = root.appendingPathComponent("回传.bin")
    try payload.write(to: returning)
    precondition(b.writeObjects([returning as NSURL]))
    RunLoop.main.run(until: Date().addingTimeInterval(both ? 0.5 : 5))
}
if server {
    wait("reverse file transfer") {
        guard let urls = a.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], urls.count == 1 else { return false }
        return (try? Data(contentsOf: urls[0])) == payload
    }
}
let megabytes = Int(ProcessInfo.processInfo.environment["MB_STREAM_TEST"] ?? "72")!
let big = root.appendingPathComponent("大文件.bin")
let pattern = Data((0..<1048576).map { UInt8(truncatingIfNeeded: $0) })
if server {
    fm.createFile(atPath: big.path, contents: nil)
    let out = try FileHandle(forWritingTo: big)
    for _ in 0..<megabytes { try out.write(contentsOf: pattern) }
    try out.close()
    a.clearContents()
    precondition(a.writeObjects([big as NSURL]))
}
if both || !server {
    wait("offer") { b.types?.contains(.init("local.MacBridge.received")) == true && b.types?.contains(.fileURL) != true }
    RunLoop.main.run(until: Date().addingTimeInterval(0.5))
    precondition(b.types?.contains(.fileURL) != true)
    precondition(right.requestPaste())
    wait("stream") { b.types?.contains(.fileURL) == true }
    let urls = b.readObjects(forClasses: [NSURL.self], options: nil) as! [URL]
    let input = try FileHandle(forReadingFrom: urls[0])
    for _ in 0..<megabytes {
        let block = try input.read(upToCount: pattern.count)
        precondition(block == pattern)
    }
    precondition(input.offsetInFile == UInt64(megabytes * pattern.count))
    try input.close()
    precondition(right.resumedAt >= 4 * 1024 * 1024)
    print("PASS", megabytes, "MiB exact data, resumed at", right.resumedAt)
    b.clearContents()
    b.setString("stream complete", forType: .string)
    RunLoop.main.run(until: Date().addingTimeInterval(1))
}
if server { wait("stream reply") { a.string(forType: .string) == "stream complete" } }
left.stop()
right.stop()
a.clearContents()
a.setString("test", forType: .string)
a.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
if try Clip.read(a) != nil { fatalError("unexpected clipboard export") }
let bad = Clip(files: [.init(path: [".."], data: Data())])
do { _ = try bad.prepare(in: root.appendingPathComponent("bad")); fatalError("path traversal") } catch {}
print("PASS sensitive exclusion and invalid path")
