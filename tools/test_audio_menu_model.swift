// The pure half of the audio menu (`Shared/AudioMenuModel.swift`): its rows, its ticks, what a click means.
//
//     swiftc -parse-as-library ../objekat/Shared/TreePickerModel.swift ../objekat/Shared/AudioMenuModel.swift \
//         ../objekat/Shared/AudioLocks.swift test_audio_menu_model.swift -o /tmp/amm && /tmp/amm
//
// Exit: 0 if every assertion passes, 1 otherwise.

import Foundation

func L(_ key: String, _ arguments: CVarArg...) -> String { key }

var fails: [String] = []
var total = 0

func check(_ label: String, _ ok: Bool, _ detail: String = "") {
    total += 1
    if ok { print("ok    " + label) } else { fails.append(label); print("FAIL  \(label)  \(detail)") }
}

@main struct Main {
    static func main() {
        let labels = AudioMenuLabels(output: "Output", input: "Input", sameInputCard: "Same card as the output", sampleRate: "Rate", buffer: "Buffer", noOutputDevice: "none",
                                     cardLatency: "Card latency", other: "Other", complexLatency: "Complex latency", complexLatencyHelp: "why", isolation: "Isolate")
        var s = AudioMenuState(outputDevices: ["Speakers", "Muse"], currentOutput: "Muse",
                               sampleRates: [44100, 48000, 88200], currentSampleRate: 48000,
                               bufferSizes: [14, 64, 96, 512, 4096], currentBufferSize: 512)
        func branches(_ st: AudioMenuState) -> [TreePickerNode] {
            AudioMenuModel.sections(st, labels: labels)[0].nodes
        }
        let secs = AudioMenuModel.sections(s, labels: labels)
        check("one untitled section", secs.count == 1 && secs[0].id == "audio" && secs[0].title == nil)
        let br = branches(s)
        check("five branches, in order, Other last", br.map(\.id) == ["branch.output", "branch.input", "branch.rate", "branch.buffer", "branch.other"], "\(br.map(\.id))")
        check("they are branches, never choosable", br.allSatisfy { $0.role == .branch && !$0.isChoosable })
        check("branch names are the labels", br.map(\.name) == ["Output", "Input", "Rate", "Buffer", "Other"])
        check("details: card, same input card, rate, buffer",
              br.map(\.detail) == ["Muse", "Same card as the output", "48 kHz", "512 — 10.7 ms", nil], "\(br.map(\.detail))")
        check("the open card is ticked, only it", br[0].children.map(\.checked) == [false, true])
        check("output children keep their ids", br[0].children.map(\.id) == ["out:Speakers", "out:Muse"])
        check("the rate is ticked", br[2].children.map(\.checked) == [false, true, false])
        check("useful buffers only", br[3].children.map(\.id) == ["buf:64", "buf:512"])
        check("the buffer is ticked", br[3].children.map(\.checked) == [false, true])
        check("no note: no branch starts open", br.allSatisfy { !$0.startsOpen })
        check("the section is not foldable", !secs[0].collapsible)
        check("buffer label has ms", br[3].children[1].name == "512 — 10.7 ms", br[3].children[1].name)
        let folded = TreePickerModel.seed(secs, opensCheckedBranches: false)
        check("the popover opens on five folded lines", folded.nodes.isEmpty, "\(folded.nodes)")

        // « Latence complexe » (I-AUD-10, I-AUD-11)
        check("the option: off, choosable, says why", br[4].children.count == 2 && !br[4].children[0].checked && br[4].children[0].isChoosable && br[4].children[0].help == "why")
        check("a click on it asks for it", AudioMenuModel.action(forID: br[4].children[0].id) == .complexLatency)
        var on = s; on.complexLatency = true; let brOn = branches(on)
        check("on: ticked, said, and the buffer takes the card's name", brOn[4].children[0].checked && brOn[4].detail == "Complex latency" && brOn[3].name == "Card latency")
        check("its padlock locks it", AudioMenuModel.setting(forBranch: "branch.other") == .other && brOn[4].padlock?.enabled == true)
        // « Isoler les plugins » (I-AUD-16)
        typealias Mode = AudioLocks.Other.Isolation
        let modes = br[4].children[1]
        check("isolation: a line of its own, four modes, off ticked", modes.role == .branch && modes.detail == "off" && modes.children.map(\.checked) == [true, false, false, false])
        check("a click on a mode asks for it", modes.children.map { AudioMenuModel.action(forID: $0.id) } == Mode.allCases.map { .isolation($0) })
        check("no external plugin: said", modes.children[3].children.map(\.role) == [.note] && modes.children[1].children.isEmpty)
        var iso = s; iso.isolatable = [.init(identifier: "x,1", name: "One"), .init(identifier: "x,2", name: "Two")]; iso.isolated = ["x,2"]; iso.isolation = .chosen
        var kinds = branches(iso)[4].children[1].children[3].children
        check("the chosen kinds are ticked", kinds.map(\.name) == ["One", "Two"] && kinds.map(\.checked) == [false, true] && AudioMenuModel.action(forID: kinds[0].id) == .isolatedPlugin("x,1"))
        check("the line says it", branches(iso)[4].detail == "Isolate")
        iso.isolation = .all; kinds = branches(iso)[4].children[1].children[3].children
        check("another mode: none is ticked", kinds.allSatisfy { !$0.checked })
        iso.locks.other = .init(); let shut = branches(iso)[4].children[1].children
        check("locked: the modes and the kinds are greyed", shut.allSatisfy { !$0.isChoosable } && shut[3].children.allSatisfy { !$0.isChoosable })
        var hand = AudioLocks.Other(); hand.toggleIsolated("b"); hand.toggleIsolated("a")
        check("ticking a kind turns the mode on", hand.isolation == .chosen && hand.isolated == ["a", "b"])
        hand.toggleIsolated("b"); check("and unticks it", hand.isolated == ["a"])
        on.locks.other = .init(complexLatency: true, inputLatency: 0)
        check("closed: the row is greyed", branches(on)[4].padlock?.closed == true && !branches(on)[4].children[0].isChoosable)
        on.locks = AudioLocks(); on.lockedReason = "recording"
        check("during a recording: greyed with the reason", branches(on)[4].children[0].disabledReason == "recording" && branches(on)[4].padlock?.enabled == false)

        // a current buffer outside the list is kept
        s.currentBufferSize = 96
        check("current exotic buffer kept and ticked",
              branches(s)[3].children.filter(\.checked).map(\.id) == ["buf:96"])
        check("... and the detail names it", branches(s)[3].detail == "96 — 2.0 ms", "\(String(describing: branches(s)[3].detail))")
        // exotic device with no power of two
        check("no power of 2: whole list", AudioMenuModel.usefulBufferSizes([14, 96], current: 0) == [14, 96])
        check("nothing at all: nothing", AudioMenuModel.usefulBufferSizes([], current: 0).isEmpty)

        // note under the rates: inside its branch, which starts open
        s.sampleRateNote = "moved"
        let rateBranch = branches(s)[2]
        check("a note closes the rates and is not choosable",
              rateBranch.children.last?.role == .note && rateBranch.children.last?.isChoosable == false)
        check("the rate note opens its branch", rateBranch.startsOpen)
        check("... and seed opens it even with the checked-branch rule off",
              TreePickerModel.seed(AudioMenuModel.sections(s, labels: labels), opensCheckedBranches: false).nodes == ["branch.rate"])

        // nothing open
        let none = branches(AudioMenuState())
        check("no card: output and input stay, no rate, no buffer",
              none.map(\.id) == ["branch.output", "branch.input", "branch.other"])
        check("no outputs: a note child, and the detail says none",
              none[0].children.map(\.role) == [.note] && none[0].children[0].name == "none" && none[0].detail == "none")
        check("no rate known: no detail guessed", branches(AudioMenuState(sampleRates: [44100]))[2].detail == nil)

        // ids round trip, names with colons and decimals
        check("output id round trip", AudioMenuModel.action(forID: AudioMenuModel.outputID("A: B")) == .output("A: B"))
        check("rate id round trip", AudioMenuModel.action(forID: AudioMenuModel.rateID(44100)) == .sampleRate(44100))
        check("fractional rate round trip", AudioMenuModel.action(forID: AudioMenuModel.rateID(22050.5)) == .sampleRate(22050.5))
        check("buffer id round trip", AudioMenuModel.action(forID: AudioMenuModel.bufferID(256)) == .buffer(256))
        check("unknown id", AudioMenuModel.action(forID: "rate.note") == nil && AudioMenuModel.action(forID: "rate:x") == nil)
        check("rate formatting", AudioMenuModel.formatRate(44100) == "44.1 kHz" && AudioMenuModel.formatRate(48000) == "48 kHz")

        // The input branch: « same card » first and ticked by default, then the other cards by UID.
        var t = AudioMenuState(outputDevices: ["Muse"], currentOutput: "Muse",
                               inputCards: [AudioMenuInputCard(uid: "uid-A", name: "Scarlett"),
                                            AudioMenuInputCard(uid: "uid-B", name: "Scarlett")])
        var ins = branches(t)[1]
        check("input branch is titled Input", ins.name == "Input" && ins.detail == "Same card as the output")
        check("same card first, ticked by default",
              ins.children.map(\.name) == ["Same card as the output", "Scarlett", "Scarlett"]
              && ins.children.map(\.checked) == [true, false, false], "\(ins.children.map(\.checked))")
        check("two cards with one name stay distinct rows", Set(ins.children.map(\.id)).count == 3)
        t.currentInput = "uid-B"
        ins = branches(t)[1]
        check("a chosen card is the one ticked, and names the branch",
              ins.children.map(\.checked) == [false, false, true] && ins.detail == "Scarlett")
        t.currentInput = "uid-gone"
        ins = branches(t)[1]
        check("a choice no card carries ticks nothing (the engine resets it)", ins.children.allSatisfy { !$0.checked })
        check("... and the detail falls back on the default", ins.detail == "Same card as the output")
        t.inputNote = "switching"
        ins = branches(t)[1]
        check("a note closes the input rows and is not choosable",
              ins.children.last?.role == .note && ins.children.last?.isChoosable == false)
        check("the input note opens its branch", ins.startsOpen)
        check("branch ids match no action", AudioMenuModel.action(forID: "branch.input") == nil
              && AudioMenuModel.action(forID: "branch.output") == nil)
        check("same-card id means nil", AudioMenuModel.action(forID: AudioMenuModel.inputID(nil)) == .input(nil))
        check("input id round trip (a UID with colons)", AudioMenuModel.action(forID: AudioMenuModel.inputID("AppleUSB:1-2:xyz")) == .input("AppleUSB:1-2:xyz"))
        check("input ids never meet the other prefixes",
              AudioMenuModel.action(forID: AudioMenuModel.outputID("in:x")) == .output("in:x"))

        t.lockedReason = "recording"
        let locked = branches(t).flatMap(\.children).filter { $0.role == .choice }
        check("a recording greys every choice, with its reason (M-AUD-07)",
              !locked.isEmpty && locked.allSatisfy { !$0.isChoosable && $0.disabledReason == "recording" })

        check("... and every padlock", branches(t).allSatisfy { $0.padlock?.enabled == false })
        t.lockedReason = nil
        t.locks.output = t.currentOutput; t.locks.sampleRate = 44100
        let b = branches(t)
        check("a closed padlock greys its own rows only (I-AUD-09)", b.allSatisfy { branch in
            let closed = branch.id == "branch.output" || branch.id == "branch.rate"
            return branch.padlock?.closed == closed
                && branch.children.filter { $0.role == .choice }.allSatisfy { $0.isChoosable != closed } })
        t.awaitedOutput = "Gone"; t.currentOutput = nil; t.sampleRates = []; t.currentSampleRate = 0
        let gone = branches(t)
        check("the awaited card opens its branch, its padlock stays within reach",
              gone[0].startsOpen && gone[0].padlock?.enabled == true && gone[0].detail == "Gone")
        check("so does the locked rate with no card open", gone.contains { $0.id == "branch.rate" && $0.padlock?.enabled == true })

        print("\n\(total - fails.count)/\(total) assertions passed")
        exit(fails.isEmpty ? 0 : 1)
    }
}
