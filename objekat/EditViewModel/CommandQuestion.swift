import Foundation

/// A command of the API never asks: what the interface would ask on screen is one of its PARAMETERS (M-APP-10).
/// While a command runs, a question looks here for its answer; without one it answers "cancel", so that nothing changes,
/// and the command comes back as an error that says what to pass. An explicit `app.set_dialog_policy` still answers for a
/// whole script.
final class CommandQuestion {
    /// Set for the time of ONE command (@see `CommandRegistry.execute`).
    @TaskLocal static var current: CommandQuestion?

    /// The parameters the command was called with.
    let params: [String: JSONValue]
    /// The first question left without an answer: what was asked, and what to pass.
    private(set) var unanswered: (title: String, hint: String)?

    init(params: [String: JSONValue]) { self.params = params }

    /// The values brought back to their limit, by the name of their parameter (M-APP-06): what was KEPT, or, for a list of
    /// points, how many were. @see `noteLimit`
    private(set) var limited: [String: JSONValue] = [:]

    /// `kept` is what the project holds after the write; `tolerance`, what the storage rounds.
    static func noteLimit(_ name: String, asked: Double?, kept: Double?, tolerance: Double = 0) {
        guard let asked, let kept, abs(asked - kept) > tolerance + 1e-5 * max(1, abs(kept)) else { return }
        current?.limited[name] = .number(kept)
    }

    /// `count`: how many of a list's values were brought back.
    static func noteLimited(_ name: String, count: Int) {
        if count > 0 { current?.limited[name] = .int(count) }
    }

    func leaveUnanswered(_ title: String, hint: String?) {
        if unanswered == nil { unanswered = (title, hint ?? "set app.set_dialog_policy first") }
    }

    func takeUnanswered() -> (title: String, hint: String)? {
        defer { unanswered = nil }
        return unanswered
    }
}

extension EditViewModel {

    /// True when nobody can be asked: a command is running, or the app has no window. The question is journalled as
    /// refused, and the command that raised it will say `hint`.
    func cannotAsk(_ title: String, _ info: String, hint: String?, kind: String? = nil,
                   objects: [String] = [], mappings: [String] = []) -> Bool {
        guard dialogPolicy == .ask, CommandQuestion.current != nil || !hasInterface else { return false }
        recordDialog(title, info, answer: "refused", kind: kind, objects: objects, mappings: mappings)
        CommandQuestion.current?.leaveUnanswered(title, hint: hint)
        return true
    }

    /// The running command's own answer to a yes/no question, when it was called with `parameter`.
    func commandAnswer(_ parameter: String?) -> Bool? {
        guard let parameter, case .bool(let b)? = CommandQuestion.current?.params[parameter] else { return nil }
        return b
    }
}
