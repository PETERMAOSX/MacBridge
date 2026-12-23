import Foundation

enum Mode: String, CaseIterable, Identifiable {
    case follow = "智能跟随"
    case local = "仅本机"
    case keyboard = "仅共享键盘"
    case both = "键盘和指针"
    case pointer = "仅共享指针"
    var id: Self { self }
}

// Every physical click names the destination Mac, independent of which
// machine supplied the pointer. The mini wins ties between concurrent clicks.
struct Routing {
    let mini: Bool
    private(set) var mode = Mode.follow
    private(set) var pointerAway = false
    private(set) var targetMini: Bool?
    private var stamp: UInt64 = 0
    private(set) var held = Set<UInt16>()
    private var chordAway = false

    var keyboardAway: Bool {
        if !held.isEmpty { return chordAway }
        switch mode {
        case .follow: return targetMini.map { $0 != mini } ?? false
        case .keyboard, .both: return true
        case .local, .pointer: return false
        }
    }
    var canCross: Bool { mode != .local }
    mutating func set(_ value: Mode) {
        mode = value
        if value != .follow { pointerAway = value == .both || value == .pointer }
    }
    mutating func point(_ away: Bool) {
        pointerAway = away
        if mode != .follow {
            let keys = mode == .both || mode == .keyboard
            mode = keys ? (away ? .both : .keyboard) : (away ? .pointer : .local)
        }
    }
    mutating func key(_ code: UInt16, down: Bool) -> Bool {
        let away = keyboardAway
        if down {
            chordAway = away
            held.insert(code)
        } else {
            guard held.remove(code) != nil else { return false }
        }
        return away
    }
    // In follow mode a click decides where the keyboard goes. Modifiers that are
    // already down go along, so Command-click works even as the first click there.
    // A chord with an ordinary key in it stays where it began.
    mutating func carry(_ modifiers: Set<UInt16>) -> [UInt16] {
        guard mode == .follow, !held.isEmpty, chordAway != pointerAway, held.isSubset(of: modifiers) else { return [] }
        chordAway = pointerAway
        return held.sorted()
    }
    mutating func click() -> Packet {
        stamp = ((stamp >> 1) + 1) * 2 + (mini ? 1 : 0)
        let destination = mini != pointerAway
        targetMini = destination
        return .focus(destination, stamp)
    }
    mutating func focus(_ destination: Bool, _ seq: UInt64) {
        guard seq > stamp, seq < UInt64.max / 2 else { return }
        targetMini = destination
        stamp = seq
    }
}

struct Shortcuts {
    static let labels = ["切换键盘目标", "切换指针目标", "全部切到对端或收回本机", "智能跟随与仅本机之间切换"]
    static let letters = Array("ASDFHGZXCV BQWERYT             OU IP LJ K    NM")
    // -1 means no shortcut. Only ⌃⌥Esc is always on.
    static let none = -1
    static let suggested = [40, 17, 0, 1]
    static let standard = [none, none, none, none]
    var codes = standard
    init(_ custom: [Int]? = nil) {
        guard let custom, custom.count == Self.standard.count else { return }
        let set = custom.filter { $0 != Self.none }
        if Set(set).count == set.count,
            set.allSatisfy({ Self.letters.indices.contains($0) && Self.letters[$0].isLetter })
        {
            codes = custom
        }
    }
    static func name(_ code: Int) -> String? {
        letters.indices.contains(code) && letters[code].isLetter ? "⌃⌥" + String(letters[code]) : nil
    }
    static var choices: [Int] {
        letters.indices.filter { letters[$0].isLetter }.sorted { letters[$0] < letters[$1] }
    }
}
