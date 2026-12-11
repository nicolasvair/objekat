import Foundation

// MARK: - OSC 1.0, read and written (external control, step 4)
//
// Pure: bytes in, messages out, and back. Used by the OSC HELPER process (@see OSCHelper), never by the app's main thread on
// raw network data — a malformed packet can only bring the helper down. Big-endian, everything padded to 4 bytes.
// Bundles are opened recursively (their time tag is ignored: a control is applied when it arrives).

enum OSCArgument: Equatable {
    case int(Int32)
    case float(Float)
    case double(Double)
    case long(Int64)
    case string(String)
    case blob(Data)
    case bool(Bool)
    case null

    /// The number it stands for, if it is one (a bool is 0 / 1).
    var number: Double? {
        switch self {
        case .int(let v):    return Double(v)
        case .float(let v):  return Double(v)
        case .double(let v): return v
        case .long(let v):   return Double(v)
        case .bool(let v):   return v ? 1 : 0
        case .string, .blob, .null: return nil
        }
    }
}

struct OSCMessage: Equatable {
    var address: String
    var arguments: [OSCArgument]
}

enum OSCCodec {

    /// Every message a packet holds (a bundle's included, depth-first). Malformed → what was read before the fault.
    static func decode(_ data: Data) -> [OSCMessage] {
        var out: [OSCMessage] = []
        decode(Array(data), depth: 0, into: &out)
        return out
    }

    private static func decode(_ b: [UInt8], depth: Int, into out: inout [OSCMessage]) {
        guard depth < 8, !b.isEmpty else { return }
        var r = Reader(bytes: b)
        if b.first == UInt8(ascii: "#") {
            guard r.string() == "#bundle", r.skip(8) else { return }
            while let size = r.int32(), size > 0, let element = r.take(Int(size)) {
                decode(element, depth: depth + 1, into: &out)
            }
            return
        }
        guard let address = r.string(), address.hasPrefix("/") else { return }
        var args: [OSCArgument] = []
        if r.remaining > 0, let tags = r.string(), tags.hasPrefix(",") {
            for t in tags.dropFirst() {
                switch t {
                case "i": guard let v = r.int32() else { return }; args.append(.int(v))
                case "f": guard let v = r.uint32() else { return }; args.append(.float(Float(bitPattern: v)))
                case "h": guard let v = r.uint64() else { return }; args.append(.long(Int64(bitPattern: v)))
                case "d": guard let v = r.uint64() else { return }; args.append(.double(Double(bitPattern: v)))
                case "s", "S": guard let v = r.string() else { return }; args.append(.string(v))
                case "b":
                    guard let n = r.int32(), n >= 0, let v = r.take(Int(n)), r.align() else { return }
                    args.append(.blob(Data(v)))
                case "T": args.append(.bool(true))
                case "F": args.append(.bool(false))
                case "N", "I": args.append(.null)
                case "c", "r", "m": guard r.uint32() != nil else { return }; args.append(.null)
                case "t": guard r.uint64() != nil else { return }; args.append(.null)
                default: return              // an unknown tag: its size is unknown, nothing after it can be read
                }
            }
        }
        out.append(OSCMessage(address: address, arguments: args))
    }

    /// A message as bytes.
    static func encode(_ m: OSCMessage) -> Data {
        var d = Data()
        func pad() { while d.count % 4 != 0 { d.append(0) } }
        func str(_ s: String) { d.append(contentsOf: Array(s.utf8)); d.append(0); pad() }
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        func u64(_ v: UInt64) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        str(m.address)
        var tags = ","
        for a in m.arguments {
            switch a {
            case .int: tags += "i"
            case .float: tags += "f"
            case .double: tags += "d"
            case .long: tags += "h"
            case .string: tags += "s"
            case .blob: tags += "b"
            case .bool(let v): tags += v ? "T" : "F"
            case .null: tags += "N"
            }
        }
        str(tags)
        for a in m.arguments {
            switch a {
            case .int(let v): u32(UInt32(bitPattern: v))
            case .float(let v): u32(v.bitPattern)
            case .double(let v): u64(v.bitPattern)
            case .long(let v): u64(UInt64(bitPattern: v))
            case .string(let s): str(s)
            case .blob(let b): u32(UInt32(b.count)); d.append(b); pad()
            case .bool, .null: break
            }
        }
        return d
    }

    /// What a message is worth as a control, 0…1: its first numeric argument — a float taken as it is, an integer above 1
    /// read as 0…127 (a MIDI-minded sender); no number at all (a bare trigger) is 1.
    static func controlValue(_ args: [OSCArgument]) -> Float {
        guard let first = args.first(where: { $0.number != nil }), let v = first.number else { return 1 }
        var integer = false
        switch first { case .int, .long: integer = true; default: break }
        return Float(min(max(integer && v > 1 ? v / 127 : v, 0), 1))
    }

    private struct Reader {
        let bytes: [UInt8]
        var pos = 0
        init(bytes: [UInt8]) { self.bytes = bytes }
        var remaining: Int { bytes.count - pos }
        mutating func take(_ n: Int) -> [UInt8]? {
            guard n >= 0, remaining >= n else { return nil }
            defer { pos += n }
            return Array(bytes[pos..<pos + n])
        }
        mutating func skip(_ n: Int) -> Bool { take(n) != nil }
        mutating func align() -> Bool { let p = (4 - pos % 4) % 4; return skip(p) }
        mutating func string() -> String? {
            guard let end = bytes[pos...].firstIndex(of: 0) else { return nil }
            let s = String(decoding: bytes[pos..<end], as: UTF8.self)
            pos = end + 1
            return align() ? s : nil
        }
        mutating func uint32() -> UInt32? {
            guard let b = take(4) else { return nil }
            return b.reduce(0) { $0 << 8 | UInt32($1) }
        }
        mutating func int32() -> Int32? { uint32().map { Int32(bitPattern: $0) } }
        mutating func uint64() -> UInt64? {
            guard let b = take(8) else { return nil }
            return b.reduce(0) { $0 << 8 | UInt64($1) }
        }
    }
}
