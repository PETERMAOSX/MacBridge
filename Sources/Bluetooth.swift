import CoreBluetooth
import CryptoKit
import Foundation
import Network

enum Transport: String, CaseIterable, Identifiable {
    case auto = "自动"
    case lan = "仅局域网"
    case bluetooth = "仅蓝牙"
    var id: Self { self }
}

// Network.framework handles TLS for both paths. A loopback-only socket pair
// adapts its encrypted byte stream to Core Bluetooth's L2CAP streams.
final class StreamBridge: NSObject, StreamDelegate {
    private let input: InputStream
    private let output: OutputStream
    private var listener: NWListener?
    private var wire: NWConnection?
    private var queued = Data()
    private var sending = false
    private var reading = false
    private var closed = false
    private var ready = false
    var failed: () -> Void = {}
    var accepted: (NWConnection) -> Void = { _ in }
    init(input: InputStream, output: OutputStream) {
        self.input = input
        self.output = output
    }
    func start(_ key: PairKey, server: Bool) throws {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let plain = NWParameters(tls: nil, tcp: tcp)
        let tls = key.parameters()
        let receiving = server ? tls : plain
        receiving.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let gate = try NWListener(using: receiving)
        listener = gate
        gate.newConnectionHandler = { [weak self, weak gate] peer in
            guard let self, !self.closed, let gate, self.listener === gate else {
                peer.cancel()
                return
            }
            self.listener = nil
            gate.cancel()
            if server { self.accepted(peer) } else { self.bind(peer) }
        }
        let outgoing = server ? plain : tls
        gate.stateUpdateHandler = { [weak self, weak gate] state in
            guard let self, !self.closed, let gate, self.listener === gate else { return }
            switch state {
            case .ready:
                guard let port = gate.port else {
                    self.fail()
                    return
                }
                let c = NWConnection(host: "127.0.0.1", port: port, using: outgoing)
                if server { self.bind(c) } else { self.accepted(c) }
            case .failed: self.fail()
            default: break
            }
        }
        gate.start(queue: .main)
        for stream in [input as Stream, output as Stream] {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .common)
            stream.open()
        }
    }
    private func bind(_ connection: NWConnection) {
        wire = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready:
                self.ready = true
                self.readStream()
                self.readSocket()
            case .failed, .cancelled: self.fail()
            default: break
            }
        }
        connection.start(queue: .main)
    }
    private func readStream() {
        guard ready, !closed, !sending, input.hasBytesAvailable, let wire else { return }
        var buf = [UInt8](repeating: 0, count: 8192)
        let n = input.read(&buf, maxLength: 8192)
        guard n > 0 else {
            fail()
            return
        }
        sending = true
        wire.send(
            content: Data(buf.prefix(n)),
            completion: .contentProcessed { [weak self] err in
                guard let self else { return }
                self.sending = false
                if err != nil { self.fail() } else { self.readStream() }
            })
    }
    private func readSocket() {
        guard ready, !closed, !reading, queued.isEmpty, let wire else { return }
        reading = true
        wire.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, end, err in
            guard let self, !self.closed else { return }
            self.reading = false
            if end || err != nil {
                self.fail()
                return
            }
            if let data { self.queued = data }
            self.flush()
        }
    }
    private func flush() {
        while !closed && !queued.isEmpty && output.hasSpaceAvailable {
            let n = queued.withUnsafeBytes { raw in
                output.write(raw.bindMemory(to: UInt8.self).baseAddress!, maxLength: raw.count)
            }
            if n < 0 {
                fail()
                return
            }
            if n == 0 { return }
            queued.removeFirst(n)
        }
        readSocket()
    }
    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        guard !closed else { return }
        switch eventCode {
        case .hasBytesAvailable: readStream()
        case .hasSpaceAvailable: flush()
        case .errorOccurred, .endEncountered: fail()
        default: break
        }
    }
    private func fail() {
        guard !closed else { return }
        stop()
        failed()
    }
    func stop() {
        guard !closed else { return }
        closed = true
        listener?.cancel()
        wire?.cancel()
        for s in [input as Stream, output as Stream] {
            s.delegate = nil
            s.remove(from: .main, forMode: .common)
            s.close()
        }
    }
}

final class Radio: NSObject, CBPeripheralManagerDelegate, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let key: PairKey
    private let server: Bool
    private let serviceID: CBUUID
    private let portID = CBUUID(string: "D778EF8F-F907-40A5-8142-C72A1760C60B")
    private var publisher: CBPeripheralManager?
    private var scanner: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var psm: CBL2CAPPSM?
    private var channel: CBL2CAPChannel?
    private var bridge: StreamBridge?
    private var timeout: DispatchWorkItem?
    private var stopped = false
    var state: (String) -> Void = { _ in }
    var connected: (NWConnection) -> Void = { _ in }
    var lost: () -> Void = {}
    init(_ key: PairKey, server: Bool) {
        self.key = key
        self.server = server
        serviceID = CBUUID(data: Data(SHA256.hash(data: Data("MacBridge BLE 2".utf8) + key.bytes).prefix(16)))
    }
    func start() {
        if server {
            publisher = CBPeripheralManager(delegate: self, queue: .main)
        } else {
            scanner = CBCentralManager(delegate: self, queue: .main)
        }
    }
    func stop() {
        stopped = true
        timeout?.cancel()
        bridge?.stop()
        bridge = nil
        channel = nil
        if publisher?.state == .poweredOn {
            publisher?.stopAdvertising()
            if let psm { publisher?.unpublishL2CAPChannel(psm) }
            publisher?.removeAllServices()
        }
        if scanner?.state == .poweredOn {
            scanner?.stopScan()
            if let peripheral { scanner?.cancelPeripheralConnection(peripheral) }
        }
        peripheral?.delegate = nil
        scanner?.delegate = nil
        publisher?.delegate = nil
    }
    private func error(_ message: String) {
        guard !stopped else { return }
        state(message)
        lost()
    }
    private func armTimeout() {
        timeout?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.error("蓝牙连接超时，重新搜索") }
        timeout = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: task)
    }
    private func available(_ status: CBManagerState) -> Bool {
        if stopped { return false }
        switch status {
        case .poweredOn: return true
        case .unauthorized: state("请在隐私与安全性中允许蓝牙")
        case .unsupported: state("本机不支持低功耗蓝牙")
        case .poweredOff: state("蓝牙未打开")
        default: state("等待蓝牙就绪")
        }
        if channel != nil || peripheral != nil { lost() }
        return false
    }
    func peripheralManagerDidUpdateState(_ manager: CBPeripheralManager) {
        guard available(manager.state) else { return }
        state("正在发布蓝牙服务")
        manager.publishL2CAPChannel(withEncryption: false)  // TLS-PSK authenticates and encrypts the stream.
    }
    func peripheralManager(_ manager: CBPeripheralManager, didPublishL2CAPChannel PSM: CBL2CAPPSM, error: Error?) {
        guard !stopped else { return }
        guard error == nil, PSM > 0 else {
            self.error("无法发布蓝牙通道")
            return
        }
        psm = PSM
        let service = CBMutableService(type: serviceID, primary: true)
        let bytes = Data([UInt8(PSM & 255), UInt8(PSM >> 8)])
        service.characteristics = [
            CBMutableCharacteristic(type: portID, properties: .read, value: bytes, permissions: .readable)
        ]
        manager.add(service)
    }
    func peripheralManager(_ manager: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard !stopped else { return }
        if error != nil {
            self.error("蓝牙服务不可用")
            return
        }
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceID]])
    }
    func peripheralManagerDidStartAdvertising(_ manager: CBPeripheralManager, error: Error?) {
        if error != nil { self.error("蓝牙广播失败") } else { state("等待 Air 通过蓝牙连接") }
    }
    func peripheralManager(_ manager: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error: Error?) {
        open(channel)
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard available(central.state) else { return }
        state("正在搜索配对的 mini")
        central.scanForPeripherals(withServices: [serviceID])
    }
    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard !stopped, self.peripheral == nil else { return }
        self.peripheral = peripheral
        central.stopScan()
        peripheral.delegate = self
        armTimeout()
        state("正在建立蓝牙连接")
        central.connect(peripheral)
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([serviceID])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        self.error("蓝牙连接失败")
    }
    func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) { self.error("蓝牙连接已断开") }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == serviceID }) else {
            self.error("未找到蓝牙服务")
            return
        }
        peripheral.discoverCharacteristics([portID], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let c = service.characteristics?.first(where: { $0.uuid == portID }) else {
            self.error("未找到蓝牙端口")
            return
        }
        peripheral.readValue(for: c)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let d = characteristic.value, d.count == 2 else {
            self.error("无法读取蓝牙端口")
            return
        }
        peripheral.openL2CAPChannel(UInt16(d[0]) | (UInt16(d[1]) << 8))
    }
    func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) { open(channel) }
    private func open(_ candidate: CBL2CAPChannel?) {
        guard !stopped, channel == nil else {
            candidate?.inputStream.close()
            candidate?.outputStream.close()
            return
        }
        guard let candidate else {
            error("蓝牙数据通道建立失败")
            return
        }
        channel = candidate
        publisher?.stopAdvertising()
        armTimeout()
        state("正在验证蓝牙对端")
        let stream = StreamBridge(input: candidate.inputStream, output: candidate.outputStream)
        bridge = stream
        stream.failed = { [weak self] in self?.error("蓝牙通道关闭") }
        stream.accepted = { [weak self] connection in
            guard let self, !self.stopped else {
                connection.cancel()
                return
            }
            self.timeout?.cancel()
            self.connected(connection)
        }
        do { try stream.start(key, server: server) } catch { self.error("蓝牙适配失败") }
    }
}
