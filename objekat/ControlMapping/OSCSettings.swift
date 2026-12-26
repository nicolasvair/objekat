import Foundation

/// The OSC ports of a project (@see OSCBridge). Alone in its file: the document holds it, and compiles without the bridge.
struct OSCSettings: Codable, Equatable {
    var enabled = false
    var listenPort = 8000
    var replyPort = 9000
}
