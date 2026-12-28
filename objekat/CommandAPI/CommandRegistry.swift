import Foundation

// MARK: - Command error

/// The error handed back to the client. The `code` is a STABLE contract: a third-party script
/// must be able to branch on it without reading the message (which is English, meant for a human).
struct CommandError: Error, Sendable {

    enum Code: String, Sendable {
        case unknown_command   // the command name is not in the registry
        case bad_params        // a parameter is missing, of the wrong type, or out of range
        case not_found         // the named object / stem / job does not exist
        case invalid_state     // the app is not in a state that allows the operation
        case engine_error      // the audio engine refused or failed
        case timeout           // the wait expired (wait_idle, job.wait)
        /// A safety net: any untyped Swift error coming up out of an adapter. It was not in the
        /// original list, but without it an unforeseen exception would carry no stable code.
        case internal_error
    }

    let code: Code
    let message: String
    /// Optional machine-readable context (the list of what is still in flight for `timeout`,
    /// the offending identifier for `not_found`…).
    var details: JSONValue? = nil

    /// A uniform wrapper: anything that is not already a `CommandError` becomes `internal_error`.
    static func wrap(_ error: Error) -> CommandError {
        if let e = error as? CommandError { return e }
        return CommandError(code: .internal_error, message: String(describing: error))
    }

    var jsonObject: JSONValue {
        var o: [String: JSONValue] = ["code": .string(code.rawValue), "message": .string(message)]
        if let details { o["details"] = details }
        return .object(o)
    }
}

// MARK: - A command's parameters

/// Typed access to the parameter dictionary. Each accessor produces an explicit, uniform
/// `bad_params` — without which the ~20 adapters would each have reinvented their own message.
struct CommandParams: Sendable {

    let raw: [String: JSONValue]

    init(_ raw: [String: JSONValue] = [:]) { self.raw = raw }

    var isEmpty: Bool { raw.isEmpty }

    private func missing(_ key: String, _ type: String) -> CommandError {
        CommandError(code: .bad_params, message: "parameter '\(key)' (\(type)) required")
    }
    private func wrongType(_ key: String, _ expected: String, _ got: JSONValue) -> CommandError {
        CommandError(code: .bad_params,
                     message: "parameter '\(key)': \(expected) expected, \(got.typeName) received")
    }

    // MARK: Required

    func string(_ key: String) throws -> String {
        guard let v = raw[key] else { throw missing(key, "string") }
        guard let s = v.stringValue else { throw wrongType(key, "string", v) }
        return s
    }

    func double(_ key: String) throws -> Double {
        guard let v = raw[key] else { throw missing(key, "number") }
        guard let d = v.doubleValue else { throw wrongType(key, "number", v) }
        return d
    }

    func int(_ key: String) throws -> Int {
        guard let v = raw[key] else { throw missing(key, "int") }
        guard let i = v.intValue else { throw wrongType(key, "int", v) }
        return i
    }

    func bool(_ key: String) throws -> Bool {
        guard let v = raw[key] else { throw missing(key, "bool") }
        guard let b = v.boolValue else { throw wrongType(key, "bool", v) }
        return b
    }

    func array(_ key: String) throws -> [JSONValue] {
        guard let v = raw[key] else { throw missing(key, "array") }
        guard let a = v.arrayValue else { throw wrongType(key, "array", v) }
        return a
    }

    func uuid(_ key: String) throws -> UUID {
        let s = try string(key)
        guard let id = UUID(uuidString: s) else {
            throw CommandError(code: .bad_params, message: "parameter '\(key)': invalid UUID ('\(s)')")
        }
        return id
    }

    /// A list of UUIDs. A lone string is accepted too, so that `{"ids": "…"}` is not a silly
    /// mistake to hunt down from a script.
    func uuids(_ key: String) throws -> [UUID] {
        if let v = raw[key], v.stringValue != nil { return [try uuid(key)] }
        let items = try array(key)
        return try items.map { element in
            guard let s = element.stringValue, let id = UUID(uuidString: s) else {
                throw CommandError(code: .bad_params,
                                   message: "parameter '\(key)': a list of UUIDs was expected")
            }
            return id
        }
    }

    // MARK: Optional (with a default value)

    func string(_ key: String, or fallback: String) throws -> String {
        raw[key] == nil ? fallback : try string(key)
    }
    func double(_ key: String, or fallback: Double) throws -> Double {
        raw[key] == nil ? fallback : try double(key)
    }
    func int(_ key: String, or fallback: Int) throws -> Int {
        raw[key] == nil ? fallback : try int(key)
    }
    func bool(_ key: String, or fallback: Bool) throws -> Bool {
        raw[key] == nil ? fallback : try bool(key)
    }

    func optionalDouble(_ key: String) throws -> Double? {
        raw[key] == nil ? nil : try double(key)
    }
    func optionalInt(_ key: String) throws -> Int? {
        raw[key] == nil ? nil : try int(key)
    }
    func optionalString(_ key: String) throws -> String? {
        raw[key] == nil ? nil : try string(key)
    }
    func optionalUUID(_ key: String) throws -> UUID? {
        raw[key] == nil ? nil : try uuid(key)
    }
}

// MARK: - Registry

/// The registry of named commands. The single entry point for external driving: the socket
/// server, `--exec` mode and the MCP shim all go through `execute`.
///
/// Everything is `@MainActor`-isolated: the model and the engine only meet there, so an adapter
/// never has to wonder which thread it is running on.
@MainActor
final class CommandRegistry {

    static let shared = CommandRegistry()

    /// Who pushes the undo. A design decision: the BUS carries it, never the caller — a script must
    /// not have to think about it. But some view-model methods already push one themselves (`cut`,
    /// `paste`, the group operations): wrapping them a second time would make two undo entries for
    /// one gesture. Hence the three cases.
    enum UndoPolicy: String, Sendable {
        case none      // a pure read command
        case bus       // the bus does pushUndo first, and removes it if nothing moved
        case handled   // the method being called handles its own undo
    }

    struct ParamSpec: Sendable {
        let name: String
        let type: String
        let required: Bool
        let doc: String

        init(_ name: String, _ type: String, required: Bool = true, _ doc: String) {
            self.name = name; self.type = type; self.required = required; self.doc = doc
        }

        var jsonObject: JSONValue {
            .object(["name": .string(name), "type": .string(type),
                     "required": .bool(required), "doc": .string(doc)])
        }
    }

    struct Command {
        let name: String
        let summary: String
        let params: [ParamSpec]
        let undo: UndoPolicy
        let handler: @MainActor (CommandParams) async throws -> JSONValue

        var jsonObject: JSONValue {
            .object(["name": .string(name), "summary": .string(summary),
                     "undo": .string(undo.rawValue),
                     "params": .array(params.map(\.jsonObject))])
        }
    }

    private(set) var commands: [String: Command] = [:]
    /// Old command name → canonical name it now resolves to. A hidden compatibility door: absent
    /// from bare `help`'s listing (it never touches `commands`), resolved transparently by
    /// `execute`, and named explicitly by `help name:` (`alias_of`) so a script upgrading its own
    /// calls can find the new name without guessing.
    private(set) var aliases: [String: String] = [:]
    private var didBootstrap = false

    /// Armed during a `batch`: the sub-commands then do NOT lay down their own undo entry,
    /// the batch carrying a single one for the whole thing.
    var suppressUndo = false

    // MARK: Registration

    func register(_ name: String,
                  summary: String,
                  params: [ParamSpec] = [],
                  undo: UndoPolicy = .none,
                  handler: @escaping @MainActor (CommandParams) async throws -> JSONValue) {
        commands[name] = Command(name: name, summary: summary, params: params,
                                 undo: undo, handler: handler)
    }

    /// Registers `oldName` as a hidden alias of `canonicalName`, which must already be (or must
    /// later be) registered. `execute` resolves it transparently; `help` with no argument never
    /// lists it, and `help name: oldName` answers the canonical command's own `jsonObject` plus
    /// `alias_of`.
    func registerAlias(_ oldName: String, for canonicalName: String) {
        aliases[oldName] = canonicalName
    }

    /// Populates the registry. Idempotent: callable from the app as from some future headless mode
    /// without any risk of registering twice.
    func bootstrap() {
        guard !didBootstrap else { return }
        didBootstrap = true
        registerIntrospection()
        registerCoreCommands()
        registerRuntimeCommands()
        // The increment-5 families: one file per family, no business logic, each adapter wired onto
        // the method the interface already calls.
        registerObjectCommands()
        registerImportFolderCommands()
        registerVideoCommands()
        registerGroupCommands()
        registerStemCommands()
        registerSoloCommands()
        registerAutomationCommands()
        registerPluginCommands()
        registerGainStageCommands()
        registerARACommands()
        registerFXLinkCommands()
        registerPresetCommands()
        registerPluginExpertCommands()
        registerAuxCommands()
        registerMIDICommands()
        registerComputerKeyboardCommands()
        registerMappingCommands()
        registerMappingKeyCommands()
        registerConsolidateCommands()
        registerDiskUsageCommands()
        registerFlacArchiveCommands()
        registerExportCommands()
        registerExportQueueCommands()
        registerTimeSelectionCommands()
        registerCrossfadeCommands()
        registerMarkerCommands()
        registerViewCommands()
        #if DEBUG
        registerSnapshotCommands()
        #endif
        registerToolCommands()
        registerTabCommands()
        registerAudioCommands()
        registerDiagCommands()
        registerVolumeEjectCommands()
        registerRecordCommands()
        registerExtensionCommands()
        registerOverlayCommands()
        registerExtensionPanelCommands()
        registerCustomScriptCommands()
        registerOSCCommands()
        registerExtensionCanvasCommands()
    }

    private func registerIntrospection() {
        register("help",
                 summary: "Lists the available commands and their parameters.",
                 params: [ParamSpec("name", "string", required: false,
                                    "Detail only this command.")]) { p in
            let all = CommandRegistry.shared.commands
            if let name = try p.optionalString("name") {
                // An alias resolves to its target's own description, with `alias_of` naming the
                // canonical command a script should call from now on.
                if let canonical = CommandRegistry.shared.aliases[name] {
                    guard let cmd = all[canonical], var obj = cmd.jsonObject.objectValue else {
                        throw CommandError(code: .not_found, message: "unknown command: \(name)")
                    }
                    obj["alias_of"] = .string(canonical)
                    return .object(obj)
                }
                guard let cmd = all[name] else {
                    throw CommandError(code: .not_found, message: "unknown command: \(name)")
                }
                return cmd.jsonObject
            }
            let sorted = all.values.sorted { $0.name < $1.name }
            return .object(["commands": .array(sorted.map(\.jsonObject)),
                            "count": .int(sorted.count)])
        }
    }

    // MARK: Execution

    /// Runs a command by name. Every output is structured: the returned value is the `result`,
    /// and every error is a typed `CommandError`.
    /// The only commands a script may still call while a project is loading (step 4 of
    /// project_load_progress_plan): reading the app's state, watching the load itself, waiting for
    /// it to finish, and reading the dialogues it may have journalled. Everything else answers
    /// `invalid_state` rather than racing a model the load is still rewriting from under it.
    /// `project.cancel_load` is an ADDITION to the plan's own list (`app.info`,
    /// `project.load_status`, `wait_idle`, `app.dialogs`) — needed to verify the Annuler button
    /// headlessly at all; flag if this extra surface is not wanted.
    private static let allowedDuringProjectLoad: Set<String> =
        ["app.info", "project.load_status", "wait_idle", "app.dialogs", "project.cancel_load",
         "tab.list"]

    /// A command the rule of an instrument group turned down (docs/plan_groupes_midi.md, E5) answers
    /// `invalid_state` with `details.reason` = the refusal (@see GroupInstrumentRefusal), whatever the gesture it
    /// drove: the doors record the refusal on the view-model, this wrapper is the one place that reads it back.
    func execute(name: String, params: CommandParams) async throws -> JSONValue {
        let vm = CommandContext.shared.viewModel
        vm?.groupInstrumentRefusal = nil
        let refusalError = Self.refusalError
        func questionError(_ q: (title: String, hint: String)) -> CommandError {
            CommandError(code: .invalid_state, message: "this command needs an answer, nothing was done: \(q.hint)",
                         details: .object(["question": .string(q.title)]))
        }
        // Diagnostic journal: the line goes out BEFORE the command runs (a command that crashes
        // the app must be the last line of the journal), the outcome after.
        let journaled = Diag.isEnabled && Self.isJournaled(name)
        let started = journaled ? CFAbsoluteTimeGetCurrent() : 0
        if journaled { Diag.log(.api, "\(name) \(Self.journalParams(params))") }
        func journalOutcome(_ outcome: @autoclosure () -> String) {
            guard journaled else { return }
            Diag.log(.api, "\(name) → \(outcome()) \(String(format: "%.1f", (CFAbsoluteTimeGetCurrent() - started) * 1000)) ms")
        }
        let result: JSONValue
        let question = CommandQuestion(params: params.raw)
        do {
            result = try await CommandQuestion.$current.withValue(question) {
                // The routes this command makes impossible, or closes in a loop, are its own question (`cut_routes`).
                guard let vm, !suppressUndo, commands[aliases[name] ?? name]?.undo != UndoPolicy.none || name == "batch" else {
                    return try await executeCommand(name: name, params: params)
                }
                vm.commandsEditing += 1
                defer { vm.commandsEditing -= 1 }
                let result = try await executeCommand(name: name, params: params)
                vm.settleRoutes()
                return result
            }
        }
        catch {
            journalOutcome("erreur " + Diag.shortenIDs(Diag.truncated(
                (error as? CommandError).map { "\($0.code.rawValue) : \($0.message)" } ?? "\(error)", 300)))
            // A door that refused did nothing, and a handler that expected its effect may complain about it
            // (`instrument.set` finding no instrument): the refusal is the answer, not the complaint.
            if let reason = vm?.takeGroupInstrumentRefusal() { throw refusalError(reason) }
            if let q = question.takeUnanswered() { throw questionError(q) }
            throw error
        }
        if let q = question.takeUnanswered() {
            journalOutcome("refus : question sans réponse")
            throw questionError(q)
        }
        if let reason = vm?.takeGroupInstrumentRefusal() {
            journalOutcome("refus groupe instrument (\(reason.rawValue))")
            throw refusalError(reason)
        }
        journalOutcome("ok")
        if !question.limited.isEmpty, case .object(var answer) = result {
            answer["limited"] = .object(question.limited)
            return .object(answer)
        }
        return result
    }

    static func refusalError(_ reason: GroupInstrumentRefusal) -> CommandError {
        let message = reason == .infiniteRow ? "the row of an infinite bus takes nothing else"
                                             : "refused by an instrument group: \(reason.rawValue)"
        return CommandError(code: .invalid_state, message: message, details: .object(["reason": .string(reason.rawValue)]))
    }

    /// The journal's own readers (`diag.status`, `diag.tail`) are not journaled: polling them
    /// would bury everything else.
    private static func isJournaled(_ name: String) -> Bool {
        name != "diag.status" && name != "diag.tail"
    }

    /// The parameters on one line, UUIDs shortened, cut at 200 characters.
    private static func journalParams(_ params: CommandParams) -> String {
        if params.isEmpty { return "{}" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(JSONValue.object(params.raw)),
              let text = String(data: data, encoding: .utf8) else { return "{…}" }
        return Diag.truncated(Diag.shortenIDs(text), 200)
    }

    private func executeCommand(name: String, params: CommandParams) async throws -> JSONValue {
        bootstrap()
        // An alias is resolved transparently: the caller sees the same behaviour as the
        // canonical name, undo policy included.
        let resolvedName = aliases[name] ?? name
        guard let command = commands[resolvedName] else {
            throw CommandError(code: .unknown_command, message: "unknown command: \(name)")
        }
        if CommandContext.shared.viewModel?.isLoadingProject == true,
           !Self.allowedDuringProjectLoad.contains(resolvedName) {
            throw CommandError(code: .invalid_state, message: "project loading")
        }

        // A direct export reads the live project: what would change it is refused (M-EXP-04). A
        // controller's message is not refused: during a render it is heard and drives nothing.
        if command.undo != .none, resolvedName != "mapping.inject", CommandContext.shared.viewModel?.directExportIsRunning == true {
            throw CommandError(code: .invalid_state,
                               message: "a direct export is running: the project is locked until it ends (or `export.cancel`)")
        }

        switch command.undo {
        case .none, .handled:
            do { return try await command.handler(params) }
            catch { throw CommandError.wrap(error) }

        case .bus:
            // Inside a batch, the batch has already pushed the undo for everyone.
            if suppressUndo {
                do { return try await command.handler(params) }
                catch { throw CommandError.wrap(error) }
            }
            let vm = try CommandContext.shared.requireViewModel()
            // A running custom script's edit (its connection showed its token): a burst of the same command on the same
            // targets — a knob turned — is ONE undo point, the controller's rule (@see UndoCoalescer, 0.5 s).
            var scriptKey: CustomScripts.UndoKey?
            if let token = CustomScripts.shared.token(forConnection: CommandCallContext.connectionID) {
                let targets = params.raw["ids"].flatMap { try? $0.encodedLine() }.map { String(decoding: $0, as: UTF8.self) }
                    ?? params.raw["id"].flatMap { try? $0.encodedLine() }.map { String(decoding: $0, as: UTF8.self) } ?? ""
                scriptKey = .init(token: token, command: resolvedName, targets: targets)
            }
            let now = ProcessInfo.processInfo.systemUptime
            if let key = scriptKey,
               !CustomScripts.shared.undo.opensPoint(key: key, now: now, pushCount: vm.undoPushCount,
                                                     depth: vm.undoStack.count) {
                // Joins the point the burst opened.
                do {
                    let result = try await command.handler(params)
                    vm.isDirty = true
                    CustomScripts.shared.undo.wrote(key: key, now: now, pushCount: vm.undoPushCount,
                                                    depth: vm.undoStack.count)
                    return result
                } catch { throw CommandError.wrap(error) }
            }
            // The comparison baseline is taken BEFORE the push: if the gesture turns out to have
            // changed nothing, the undo entry is removed (a project convention, see `cut`). `items`
            // and `stems` are deeply `Equatable` value types — the comparison is one copy less than
            // the snapshot `pushUndo` has just paid for.
            let beforeItems = vm.items
            let beforeStems = vm.stems
            let beforeDefs  = vm.consolidateDefinitions
            let beforeExtensions = vm.extensionData
            let beforeDirty = vm.isDirty

            vm.pushUndo()

            /// true = nothing moved, the point was taken back.
            @discardableResult func rollbackUndoIfUnchanged() -> Bool {
                guard vm.items == beforeItems,
                      vm.stems == beforeStems,
                      vm.consolidateDefinitions == beforeDefs,
                      vm.extensionData == beforeExtensions else { return false }
                vm.dropUndoPoint()          // gives the redo back too
                vm.isDirty = beforeDirty
                return true
            }

            do {
                let result = try await command.handler(params)
                // Only a point that stayed can be joined: a no-op's was taken back.
                if !rollbackUndoIfUnchanged(), let key = scriptKey {
                    CustomScripts.shared.undo.wrote(key: key, now: now, pushCount: vm.undoPushCount,
                                                    depth: vm.undoStack.count)
                }
                return result
            } catch {
                // A failure AFTER a partial mutation: the undo entry is kept, it is the only way back.
                // A failure with no mutation: it is removed.
                rollbackUndoIfUnchanged()
                throw CommandError.wrap(error)
            }
        }
    }

    /// Runs a full request (`{"id":…, "cmd":…, "params":{…}}`) and returns the JSON response,
    /// ready to write. Never throws: an error becomes `{"ok":false,…}`.
    func handle(request: JSONValue) async -> JSONValue {
        let id = request["id"] ?? .null
        do {
            guard let name = request["cmd"]?.stringValue else {
                throw CommandError(code: .bad_params, message: "field 'cmd' (string) required")
            }
            let result = try await execute(name: name, params: Self.params(of: request))
            return .object(["id": id, "ok": .bool(true), "result": result])
        } catch {
            return .object(["id": id, "ok": .bool(false),
                            "error": CommandError.wrap(error).jsonObject])
        }
    }

    /// A request's parameters. Two forms are accepted, the second purely for command-line
    /// ergonomics: `{"cmd":"x","params":{…}}`, or the parameters flat next to `cmd`
    /// (`{"cmd":"transport.seek","seconds":3}`). No ambiguity is possible: as soon as `params`
    /// is there, it is what counts.
    static func params(of request: JSONValue) -> CommandParams {
        if let explicit = request["params"]?.objectValue { return CommandParams(explicit) }
        guard var flat = request.objectValue else { return CommandParams() }
        flat.removeValue(forKey: "cmd")
        flat.removeValue(forKey: "id")
        return CommandParams(flat)
    }
}
