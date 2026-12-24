import AppKit
import Perception
import SwiftUI

// MARK: - The « Custom scripts » sheet of the MIDI mapping window (@see CustomScripts)
//
// The folder's scripts, one card each: the project's switch, its status, its NAMED controls (each with Learn), the whole
// MIDI devices and OSC prefixes bound raw, its serial port, its log; and the folder's doors — open it, a new script from
// the template, reload. A binding is the project's (saved with it, outside the undo).

struct CustomScriptsSheet: View {
    let viewModel: EditViewModel
    let close: () -> Void

    @State private var newName = ""
    @State private var oscDraft: [String: String] = [:]
    @State private var openLogs: Set<String> = []

    var body: some View { WithPerceptionTracking { perceivedBody } }

    private var perceivedBody: some View {
        let cs = CustomScripts.shared
        _ = cs.revision
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(L("customScripts.title")).font(.system(size: 11, weight: .semibold))
                Spacer()
                Button(L("customScripts.openFolder")) {
                    let dir = CustomScripts.directory
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(dir)
                }
                Button(L("customScripts.reload")) { cs.reload() }
            }
            HStack(spacing: 8) {
                TextField(L("customScripts.new.placeholder"), text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .onSubmit(createScript)
                Button(L("customScripts.new"), action: createScript)
                Text(L("customScripts.help")).font(.caption).foregroundColor(.secondary)
            }
            Divider()
            if cs.scripts.isEmpty {
                Text(L("customScripts.empty")).foregroundColor(.secondary).padding(.vertical, 20)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(cs.scripts) { script in card(script) }
                    ForEach(cs.loadErrors, id: \.self) { Text($0).font(.caption).foregroundColor(.red) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button(L("customScripts.done")) { cs.stopLearning(); close() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(minWidth: 720, idealWidth: 760, minHeight: 460, idealHeight: 620)
    }

    private func createScript() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        if let folder = try? CustomScripts.shared.create(named: name) {
            newName = ""
            NSWorkspace.shared.open(folder.appendingPathComponent("script.py"))
        }
    }

    // MARK: One script

    private func binding(_ s: CustomScript) -> CustomScriptBinding { viewModel.customScriptBindings[s.id] ?? CustomScriptBinding() }

    private func status(_ s: CustomScript) -> (String, Color) {
        let cs = CustomScripts.shared
        let b = binding(s)
        if !s.isAvailable { return (L("customScripts.status.unavailable"), .red) }
        if !b.enabled { return (L("customScripts.status.off"), .secondary) }
        if cs.runningSession(folder: s.id) != nil { return (L("customScripts.status.running"), .green) }
        if cs.records[s.id]?.waitsForReplug == true { return (L("customScripts.status.crashed"), .red) }
        return (L("customScripts.status.waiting"), .orange)
    }

    @ViewBuilder
    private func card(_ s: CustomScript) -> some View {
        let b = binding(s)
        let (statusText, statusColor) = status(s)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("", isOn: Binding(get: { binding(s).enabled }, set: { on in
                    viewModel.editCustomScriptBinding(s.id) { $0.enabled = on }
                    CustomScripts.shared.restart(folder: s.id)
                }))
                .toggleStyle(.switch).labelsHidden().disabled(!s.isAvailable)
                Text(s.displayName).font(.system(size: 12, weight: .semibold))
                Text(statusText).font(.caption.weight(.semibold)).foregroundColor(statusColor)
                Spacer()
                Button(L("customScripts.edit")) { NSWorkspace.shared.open(s.executableURL) }
                Button(L("customScripts.reveal")) { NSWorkspace.shared.activateFileViewerSelecting([s.executableURL]) }
            }
            if let d = s.manifest.description { Text(d).font(.callout).foregroundColor(.secondary) }
            if let why = s.unavailableReason { Text(why).font(.callout).foregroundColor(.red) }

            controlsSection(s, b)
            devicesSection(s, b)
            oscSection(s, b)
            if let serial = s.manifest.serial {
                let port = CustomScripts.shared.presentSerialPort(for: serial)
                Text(L("customScripts.serial", serial, port ?? L("customScripts.serial.absent")))
                    .font(.callout).foregroundColor(.secondary)
            }
            logSection(s)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.08)))
    }

    private func controlsSection(_ s: CustomScript, _ b: CustomScriptBinding) -> some View {
        let names = (s.controlNames + b.controls.keys.filter { !s.controlNames.contains($0) }.sorted())
        let learning = CustomScripts.shared.learnTarget
        return VStack(alignment: .leading, spacing: 4) {
            Text(L("customScripts.controls")).font(.subheadline.weight(.semibold))
            if names.isEmpty {
                Text(L("customScripts.controls.none")).font(.caption).foregroundColor(.secondary)
            }
            ForEach(names, id: \.self) { name in
                let isLearning = learning?.folder == s.id && learning?.control == name
                HStack(spacing: 8) {
                    Text(name).frame(width: 140, alignment: .leading)
                    Text(b.controls[name].map { viewModel.controlSourceLabel($0) } ?? L("customScripts.unbound"))
                        .foregroundColor(b.controls[name] == nil ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(isLearning ? L("customScripts.learning") : L("customScripts.learn")) {
                        if isLearning { CustomScripts.shared.stopLearning() }
                        else { CustomScripts.shared.startLearning(folder: s.id, control: name) }
                    }
                    .tint(isLearning ? MappingColor.tint : nil)
                    Button { viewModel.editCustomScriptBinding(s.id) { $0.controls.removeValue(forKey: name) } } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(b.controls[name] == nil)
                }
                .font(.callout)
            }
        }
    }

    private func devicesSection(_ s: CustomScript, _ b: CustomScriptBinding) -> some View {
        let candidates = viewModel.midiInputs.filter {
            !$0.isComputerKeyboard && $0.id != MidiInputResolver.allInputsID && !b.devices.map(\.name).contains($0.name)
        }
        return HStack(spacing: 6) {
            Text(L("customScripts.devices")).font(.subheadline.weight(.semibold)).frame(width: 140, alignment: .leading)
            ForEach(b.devices, id: \.self) { d in
                chip(d.name, present: viewModel.controlLiveDevice(d) != nil) {
                    viewModel.editCustomScriptBinding(s.id) { $0.devices.removeAll { $0 == d } }
                }
            }
            Menu(L("customScripts.add")) {
                ForEach(candidates, id: \.id) { d in
                    Button(d.name) {
                        viewModel.editCustomScriptBinding(s.id) { $0.devices.append(MidiDeviceRef(id: d.id, name: d.name)) }
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(candidates.isEmpty)
            Spacer()
        }
        .font(.callout)
    }

    private func oscSection(_ s: CustomScript, _ b: CustomScriptBinding) -> some View {
        HStack(spacing: 6) {
            Text(L("customScripts.osc")).font(.subheadline.weight(.semibold)).frame(width: 140, alignment: .leading)
            ForEach(b.oscPrefixes, id: \.self) { p in
                chip(p, present: viewModel.oscSettings.enabled) {
                    viewModel.editCustomScriptBinding(s.id) { $0.oscPrefixes.removeAll { $0 == p } }
                }
            }
            TextField("/prefix/*", text: Binding(get: { oscDraft[s.id] ?? "" }, set: { oscDraft[s.id] = $0 }))
                .textFieldStyle(.roundedBorder)
                .frame(width: 130)
                .onSubmit { addOSC(s) }
            Button(L("customScripts.add")) { addOSC(s) }
            if !b.oscPrefixes.isEmpty, !viewModel.oscSettings.enabled {
                Text(L("customScripts.osc.off")).font(.caption).foregroundColor(.orange)
            }
            Spacer()
        }
        .font(.callout)
    }

    private func addOSC(_ s: CustomScript) {
        let p = (oscDraft[s.id] ?? "").trimmingCharacters(in: .whitespaces)
        guard p.hasPrefix("/"), p.count > 1 else { return }
        viewModel.editCustomScriptBinding(s.id) { if !$0.oscPrefixes.contains(p) { $0.oscPrefixes.append(p) } }
        oscDraft[s.id] = ""
    }

    private func chip(_ text: String, present: Bool, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Circle().fill(present ? Color.green : Color.secondary.opacity(0.5)).frame(width: 6, height: 6)
            Text(text).lineLimit(1)
            Button(action: remove) { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(Color.secondary.opacity(0.15)))
    }

    private func logSection(_ s: CustomScript) -> some View {
        let lines = CustomScripts.shared.logs[s.id] ?? []
        let open = openLogs.contains(s.id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button {
                    if open { openLogs.remove(s.id) } else { openLogs.insert(s.id) }
                } label: {
                    Label(L("customScripts.log", lines.count), systemImage: open ? "chevron.down" : "chevron.right")
                }
                .buttonStyle(.borderless)
                if open, !lines.isEmpty {
                    Button(L("customScripts.log.clear")) { CustomScripts.shared.clearLog(s.id) }.buttonStyle(.borderless)
                }
            }
            if open {
                ScrollView {
                    Text(lines.suffix(200).joined(separator: "\n"))
                        .font(.system(.caption).monospacedDigit())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 140)
                .background(Color.black.opacity(0.06))
            }
        }
        .font(.callout)
    }
}
