import Foundation
import Darwin

// MARK: - The OSC helper process (external control, step 4)
//
// The app relaunches its OWN binary with `--osc-helper <port>` (@see OSCBridge): a process that owns the UDP socket and the
// parsing of whatever arrives from the network, so that a malformed packet or a crash there never reaches the engine. It
// talks to the app in JSON lines:
//   stdout → `{"ready": port}` once bound, `{"error": "bind", "errno": n}` before exiting if the port is taken, then one
//            `{"address", "args": [...], "from": "ip"}` per message received;
//   stdin  ← `{"host", "port", "address", "args": [...]}` per message to send (numbers are sent as floats, strings as
//            strings, `{"i": n}` as an int32). stdin closing (the app gone, whatever the reason) ends the helper.
// Called from main.swift before anything else is built: no engine, no AppKit.

enum OSCHelper {

    static func run(port: Int) -> Never {
        signal(SIGPIPE, SIG_IGN)
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { emit(["error": "socket", "errno": Int(errno)]); exit(3) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(clamping: port)).bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else { emit(["error": "bind", "errno": Int(errno)]); exit(3) }
        emit(["ready": port])

        // stdin: what to send; its end is the app's.
        Thread.detachNewThread {
            while let line = readLine(strippingNewline: true) {
                guard let data = line.data(using: .utf8),
                      let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let host = o["host"] as? String, let p = o["port"] as? Int,
                      let address = o["address"] as? String else { continue }
                let args: [OSCArgument] = (o["args"] as? [Any] ?? []).compactMap { a in
                    if let n = a as? NSNumber {
                        return CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .float(n.floatValue)
                    }
                    if let s = a as? String { return .string(s) }
                    if let d = a as? [String: Any], let i = d["i"] as? Int { return .int(Int32(clamping: i)) }
                    return nil
                }
                send(fd, OSCCodec.encode(OSCMessage(address: address, arguments: args)), host: host, port: p)
            }
            exit(0)
        }

        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            var from = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &from) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &len) }
            }
            guard n > 0 else { continue }
            let ip = String(cString: inet_ntoa(from.sin_addr))
            for m in OSCCodec.decode(Data(buffer[0..<n])) {
                emit(["address": m.address, "args": m.arguments.map(json), "from": ip])
            }
        }
    }

    private static func json(_ a: OSCArgument) -> Any {
        switch a {
        case .int(let v): return Int(v)
        case .long(let v): return Int(v)
        case .float(let v): return Double(v)
        case .double(let v): return v
        case .string(let s): return s
        case .blob(let b): return b.base64EncodedString()
        case .bool(let v): return v
        case .null: return NSNull()
        }
    }

    private static let out = NSLock()

    private static func emit(_ o: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: o) else { return }
        data.append(0x0A)
        out.lock(); defer { out.unlock() }
        data.withUnsafeBytes { _ = write(STDOUT_FILENO, $0.baseAddress, data.count) }
    }

    private static func send(_ fd: Int32, _ data: Data, host: String, port: Int) {
        var to = sockaddr_in()
        to.sin_family = sa_family_t(AF_INET)
        to.sin_port = in_port_t(UInt16(clamping: port)).bigEndian
        guard inet_pton(AF_INET, host, &to.sin_addr) == 1 else { return }
        _ = data.withUnsafeBytes { raw in
            withUnsafePointer(to: &to) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(fd, raw.baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }
}
