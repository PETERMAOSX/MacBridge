import AppKit
import Foundation

// Only relative names and lengths go over the wire. A pull names a copy ID
// and an index into the sender's immutable list, never a path to open.
struct FileOffer: Codable {
    struct Node: Codable {
        let path: [String]
        let size: Int64? // directories have no size
    }
    let id: UUID
    let nodes: [Node]
    static let automatic: Int64 = 16 * 1024 * 1024
    static let block = 512 * 1024
    func total() throws -> Int64 {
        guard !nodes.isEmpty, nodes.count <= 4096 else { throw Clip.Failure.invalid }
        var bytes: Int64 = 0
        for node in nodes {
            let n = node.size ?? 0
            guard n >= 0, n <= Int64.max - bytes else { throw Clip.Failure.invalid }
            bytes += n
        }
        return bytes
    }
}

enum StreamMessage: Codable {
    case offer(FileOffer)
    case pull(UUID, Int, Int64)
    case block(UUID, Int, Int64, Data)
    case unavailable(UUID)
    case complete(UUID)
}

final class FileSource {
    private struct Origin {
        let url: URL
        let info: stat
    }
    private var origins = [Origin]()
    private var nodes = [FileOffer.Node]()
    private(set) var offer = FileOffer(id: UUID(), nodes: [])
    let version: Int
    private(set) var total: Int64 = 0
    init(_ board: NSPasteboard, version: Int) throws {
        self.version = version
        guard let items = board.pasteboardItems, !items.isEmpty,
            !items.contains(where: { $0.types.contains { Clip.excluded.contains($0.rawValue) } })
        else { throw Clip.Failure.invalid }
        for item in items {
            guard let raw = item.string(forType: .fileURL), let url = URL(string: raw), url.isFileURL else { throw Clip.Failure.invalid }
            try collect(url, [url.lastPathComponent])
        }
        offer = FileOffer(id: UUID(), nodes: nodes)
        total = try offer.total()
    }
    private func collect(_ url: URL, _ path: [String]) throws {
        guard nodes.count < 4096, path.count <= 64 else { throw Clip.Failure.tooLarge }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw Clip.Failure.invalid }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFDIR || kind == S_IFREG else { throw Clip.Failure.invalid }
        origins.append(Origin(url: url, info: info))
        nodes.append(.init(path: path, size: kind == S_IFREG ? info.st_size : nil))
        if kind == S_IFDIR {
            for name in try FileManager.default.contentsOfDirectory(atPath: url.path) {
                try collect(url.appendingPathComponent(name), path + [name])
            }
        }
    }
    func read(_ index: Int, _ offset: Int64) throws -> Data {
        guard nodes.indices.contains(index), let size = nodes[index].size, offset >= 0, offset < size else { throw Clip.Failure.invalid }
        let original = origins[index]
        let fd = open(original.url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Clip.Failure.invalid }
        defer { close(fd) }
        func unchanged() -> Bool {
            var info = stat()
            let old = original.info
            return fstat(fd, &info) == 0 && info.st_ino == old.st_ino && info.st_dev == old.st_dev
                && info.st_size == size && info.st_mtimespec.tv_sec == old.st_mtimespec.tv_sec
                && info.st_mtimespec.tv_nsec == old.st_mtimespec.tv_nsec
        }
        guard unchanged() else { throw Clip.Failure.invalid }
        let n = min(FileOffer.block, Int(size - offset))
        var data = Data(count: n)
        let count = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress!, n, offset) }
        guard count == n, unchanged() else { throw Clip.Failure.invalid }
        return data
    }
}

final class FileSink {
    let offer: FileOffer
    let total: Int64
    let root: URL
    private(set) var index = 0
    private(set) var offset: Int64 = 0
    private(set) var written: Int64 = 0
    private(set) var items: [NSPasteboardItem]?
    var published = false
    var requested = false
    var awaiting: Date?
    private var started = Date()
    private var lastReport = Date.distantPast
    init(_ offer: FileOffer, cache: URL) throws {
        self.offer = offer
        total = try offer.total()
        root = cache.appendingPathComponent(UUID().uuidString)
        guard total > 0 else { throw Clip.Failure.invalid }
    }
    deinit { if !published { try? FileManager.default.removeItem(at: root) } }
    func begin() throws {
        guard items == nil else { return }
        let capacity = try root.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = capacity.volumeAvailableCapacityForImportantUsage, total > free - 128 * 1024 * 1024 {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        // Reuse the path checks, exclusive creation, and quarantine of normal clips.
        let skeleton = Clip(files: offer.nodes.map { .init(path: $0.path, data: $0.size == nil ? nil : Data()) })
        items = try skeleton.prepare(in: root)
        started = Date()
        skipEmpty()
    }
    private func skipEmpty() {
        while index < offer.nodes.count && (offer.nodes[index].size ?? 0) == 0 { index += 1 }
    }
    func append(_ i: Int, _ position: Int64, _ bytes: Data) throws {
        guard items != nil, i == index, position == offset, offer.nodes.indices.contains(i),
            let length = offer.nodes[i].size, bytes.count == min(FileOffer.block, Int(length - offset)) else { throw Clip.Failure.invalid }
        let url = offer.nodes[i].path.reduce(root) { $0.appendingPathComponent($1, isDirectory: false) }
        let fd = open(url.path, O_WRONLY | O_NOFOLLOW | O_APPEND)
        guard fd >= 0 else { throw Clip.Failure.invalid }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size == offset,
            bytes.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress!, bytes.count) }) == bytes.count
        else { throw Clip.Failure.invalid }
        written += Int64(bytes.count)
        offset += Int64(bytes.count)
        if offset == length { index += 1; offset = 0; skipEmpty() }
    }
    func progress() -> String? {
        guard Date().timeIntervalSince(lastReport) > 0.35 else { return nil }
        lastReport = Date()
        let speed = Double(written) / max(0.001, lastReport.timeIntervalSince(started))
        let seconds = Double(total - written) / max(1, speed)
        return String(format: "%.1f%% · %.1f MiB/s · 约 %.0f 秒", Double(written) * 100 / Double(total), speed / 1048576, seconds)
    }
}
