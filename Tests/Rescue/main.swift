// A reproducible one-way LAN stall with a local TLS stream in place of BLE.
// This measures scheduling and duplicate suppression, not wireless latency.
import Foundation

#if !TESTING || !LOCAL_TEST
    #error("Use -DTESTING -DLOCAL_TEST")
#endif
let a = Link()
let b = Link()
let key = PairKey()
func wait(_ predicate: () -> Bool) {
    let end = Date().addingTimeInterval(5)
    while !predicate() && Date() < end {
        RunLoop.main.run(until: Date().addingTimeInterval(0.001))
    }
    precondition(predicate())
}
var i1: InputStream?
var i2: InputStream?
var o1: OutputStream?
var o2: OutputStream?
Stream.getBoundStreams(withBufferSize: 512, inputStream: &i1, outputStream: &o2)
Stream.getBoundStreams(withBufferSize: 512, inputStream: &i2, outputStream: &o1)
let left = StreamBridge(input: i1!, output: o1!)
let right = StreamBridge(input: i2!, output: o2!)
left.accepted = a.attachRadio
right.accepted = b.attachRadio
var radio = 0
var lan = 0
var starts = 0
a.sample = { blue, _ in if blue { radio += 1 } else { lan += 1 } }
a.changed = { if $0 { starts += 1 } }
var got = [Packet]()
var expected = [Packet]()
b.received = { got.append($0) }
a.start(key, server: true, host: "")
b.start(key, server: false, host: "127.0.0.1")
wait { a.online && b.online }
try left.start(key, server: true)
try right.start(key, server: false)
wait { a.dual && b.dual && lan >= 3 && radio >= 3 }
var delays = [Double]()
for i in 1...20 {
    RunLoop.main.run(until: Date().addingTimeInterval(Double((i * 7) % 39) / 1000.0))
    a.useRadio(false)
    a.blackholeLAN(for: 0.06)
    let msg = Packet.focus(true, UInt64(i))
    expected.append(msg)
    let t = ProcessInfo.processInfo.systemUptime
    a.send(msg)
    wait { got.count >= i }
    delays.append((ProcessInfo.processInfo.systemUptime - t) * 1000)
    wait { a.confirmed }
    precondition(got == expected && starts == 1)
}
delays.sort()
print(
    String(
        format: "PASS count=%d min=%.2f median=%.2f p95=%.2f max=%.2f ms", got.count, delays[0], delays[10],
        delays[18], delays[19]))
a.stop()
b.stop()
left.stop()
right.stop()
