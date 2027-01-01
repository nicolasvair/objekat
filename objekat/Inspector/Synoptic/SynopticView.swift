import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import Perception

// MARK: - Signal view (pure rendering)

struct SynopticView: View {
    let root: SynopticNode
    /// The selected cards. A SET, and held by the view-model rather than by a `@State` of this
    /// view: every batch gesture (⌫ ⌘C ⌘V ⌘D, a drag onto another object) needs the chain's
    /// reading order, which only the model knows. @see EditViewModel.selectedPluginIDs
    @Binding var selection: Set<UUID>
    /// The instrument card's highlight — its own slot, exclusive with `selection`. An instrument
    /// is not in the FX chain (it lives in `SoundObject.instruments`), so not one of the batch
    /// gestures can act on it; letting it into the set would arm them all over something they
    /// cannot touch, and ⌫ would then eat the key to do nothing.
    @Binding var selectedInstrumentID: UUID?
    var scrolls = true              // false = embedded (the parent handles the scrolling)
    /// Embedded only (`scrolls == false`): the VISIBLE size of the scroll view the parent has put this
    /// view in. The marquee's surface is stretched to it, so that a drag may begin in the empty room round
    /// the chain too. nil = unknown: the surface is then the padded canvas and no more.
    var embeddedViewport: CGSize? = nil
    /// The colour of the object's FRAME (§B.5, D7: `customColor ?? stemColor`). The frame is laid for an
    /// OBJECT host only — one that has a mixer (`mix != nil`): a clip, a MIDI clip, a group, an aux; never
    /// for a stem or the Main (their popover). nil = a neutral grey until the caller passes the colour.
    var frameColor: Color? = nil
    /// A MIDI clip: shows the 'MIDI' zone (the instrument) at the head instead of the Source pill.
    var isMIDI: Bool = false
    /// The instruments of the MIDI zone, played in parallel (empty = the '+' slot).
    var midiInstruments: [SynopticPlugin] = []
    /// A group whose instrument slot is closed (the rule refuses): the slot greys and this is its tooltip.
    var instrumentSlotRefusal: String? = nil
    /// An orange triangle on the empty slot: a MIDI recording zone with no instrument (its takes would be muted).
    var instrumentWarning: Bool = false
    /// An empty MIDI clip: its FX are compiled but off (plan 2.5), the chain is drawn greyed.
    var fxPassive: Bool = false
    /// An audio clip: shows the 'audio file' zone (speed / st / bpm) at the head. nil otherwise.
    var audioFile: SynopticAudioFile? = nil
    /// The output mix (volume / pan / mute) in the 'clip' zone. nil for a bus.
    var mix: SynopticMix? = nil
    /// Selectable stems at the foot (the 'stems' zone, replacing Out). nil for a bus.
    var stems: [SynopticStem]? = nil
    /// A recording zone (a group that can record): its 'input' zone hangs at the top, outside the frame.
    /// nil for everything else.
    var recordInput: SynopticRecordInput? = nil
    /// A group's child: a read-only 'output' zone (→ the parent group) in place
    /// of the stems zone. Mutually exclusive with `stems`.
    var groupRouting: SynopticGroupRouting? = nil
    /// The departures that exist, one CARD each beside the trunk (@see SendCardView). Empty = none yet.
    var sends: [SynopticSend] = []
    /// This object can send (a clip, a group, a MIDI clip: not an aux, a stem or the Main): it gets the
    /// card column and the "+ Send to…" button even with no send yet.
    var canSend: Bool = false
    /// An aux: the sends it RECEIVES, listed at the head of the chain (the signal comes in there). Empty = no list.
    var receivedSends: [SynopticSend] = []
    /// Non-nil ⇒ the chain's head carries the 'infinite' checkbox (a top-level aux / group).
    var infinite: SynopticInfinite? = nil
    /// Non-nil ⇒ a group, which can have its own tempo.
    var ownTempo: SynopticOwnTempo? = nil
    /// Non-nil ⇒ looping is available: a group (the chain head) or a MIDI clip (the MIDI zone).
    /// Audio has its own badge in `audioFile` (@see [[loop-item-plan]]).
    var loop: SynopticLoop? = nil
    /// A consolidated INSTANCE (closed clip or open stage): its source is the shared CONTENT, shown as a
    /// pill with the definition's name — double click opens it for editing (or validates it when it
    /// is open). Replaces the 'audio file' zone and the Source pill. The instance's own FX, mix, sends
    /// and stem are the instance's: fully interactive, closed or open.
    var contentPill: SynopticContentPill? = nil
    /// The width of the signal along the chain (@see SynopticWidthFlow), computed by the bound view once per
    /// chain change: one wire for mono, two for stereo, an orange merge / split where a plugin's input is not
    /// the width it is fed. Empty = nothing to say (the demo): the wires keep their single look.
    var widthFlow = SynopticWidthFlow()
    var actions = SynopticActions()

    // The marquee's state, all of it torn down at the end of the gesture. @see marqueeGesture
    /// The send whose handle the hand is on or drags: its wire is drawn solid and bright, the others faded.
    @State private var focusedSendWire: UUID? = nil
    @State private var marqueeOrigin: CGPoint? = nil
    @State private var marqueeCurrent: CGPoint? = nil
    /// What was selected when the rectangle started: ⇧ and ⌘ recompute from it at every frame.
    @State private var marqueeBase: Set<UUID> = []
    /// The send cards already selected when the marquee began (⇧ / ⌘ build on them).
    @State private var marqueeSendBase: Set<UUID> = []
    @State private var marqueeAdds = false
    @State private var marqueeFlips = false
    /// The multiple selection a plain click has just collapsed onto one of its cards, and when.
    /// The first click of a double click IS such a click (the card's single tap fires before
    /// the name's double tap): without this the double click would only ever see one card.
    @State private var collapsedSelection: (ids: Set<UUID>, at: TimeInterval)? = nil

    // The '+' (§B.2, §B.3). Both are held by a STABLE name (@see SynopticStablePlus): the bound view
    // rebuilds the graph several times a second (the VU poll) and a parallel's branches get fresh series
    // ids at every build, so a key of the build would forget the hover and cancel a drag in flight.
    /// The '+' whose line is under the pointer (the ONE hover hit test, @see SynopticHoverTracker).
    @State private var hoveredPlus: SynopticStablePlus? = nil
    /// The drag in flight out of a '+': which one, and how far the hand has gone.
    @State private var plusDrag: PlusDrag? = nil
    /// The wire under the pointer that has a channel menu of its own (@see hoveredChannelWire): read by the
    /// canvas' right click. Nothing is written over it (request of 20 October 2026: the tooltip hid everything).
    @State private var hoveredWire: HoveredWire? = nil
    /// An instrument is being held over the (empty) instrument slot: its dashed border turns accent.
    @State private var instrumentSlotTargeted = false
    /// This slot's key for the band at the bottom of the timeline (@see PluginDropHint): one per view, since an
    /// object's signal view and an input's popup can both be open.
    @State private var instrumentSlotHintID = UUID()

    private enum HoveredWire: Equatable {
        /// A STEREO cable: the cable point it belongs to, and its menu (the choice in force, the choices
        /// offered).
        case cable(point: CablePoint, menu: CableMenu)
        /// The wire that leaves a stereo audio file (or runs on from it to the first card): its channel choice.
        case source(current: SourceChannelChoice)
    }

    private struct PlusDrag: Equatable {
        let key: SynopticStablePlus
        var translation: CGSize
    }

    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        Group {
            if scrolls {
                // The visible size is read from OUTSIDE the scroll view: inside it, the content is only
                // ever proposed its own size. `GeometryReader`'s closure is evaluated outside the tracked
                // body, hence its own `WithPerceptionTracking`.
                GeometryReader { geo in WithPerceptionTracking {
                    ScrollView([.horizontal, .vertical]) {
                        surface(diagram(available: geo.size.width), viewport: geo.size, pad: Self.scrollPad)
                    }
                } }
            } else {
                surface(diagram(available: embeddedViewport?.width), viewport: embeddedViewport ?? .zero, pad: Self.embeddedPad)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { selection = []; selectedInstrumentID = nil }   // a click in empty space → deselect
    }

    /// The room round the canvas: horizontal, vertical. In a scroll view of its own (the popovers, the
    /// window) it is 20 pt all round; embedded in the object inspector it is 8 pt on the sides and 16 above
    /// and below (the 8 of this view + the 8 the inspector's column used to add on its own, now taken in
    /// here so that the whole of it belongs to the marquee's surface).
    private static let scrollPad = CGSize(width: 20, height: 20)
    private static let embeddedPad = CGSize(width: 8, height: 16)

    /// What the marquee is drawn on: the canvas, its padding, and at LEAST the visible area. A scroll
    /// view lays content smaller than itself in the MIDDLE of its area, on both axes (measured on
    /// macOS 15: a content of 140 × 140 in 300 × 360 sits at x 80, y 110), so the stretched surface is
    /// centred as well and the canvas stays exactly where it was. The gesture lives on this surface and
    /// not on the canvas: the canvas stops 16 pt above Source and below Out, and everything beyond used to
    /// be a place a rectangle could not begin. Its points are brought back into the canvas's own
    /// coordinates (@see SynopticMarquee.canvasPoint); the canvas keeps its own hit shape and context menu.
    @ViewBuilder
    private func surface(_ d: SynopticLayout.Diagram, viewport: CGSize, pad: CGSize) -> some View {
        let toCanvas: (CGPoint) -> CGPoint = { p in
            SynopticMarquee.canvasPoint(p, surface: viewport, canvas: d.canvasSize, pad: pad,
                                        centredX: true, centredY: true)
        }
        canvas(d)
            .padding(EdgeInsets(top: pad.height, leading: pad.width, bottom: pad.height, trailing: pad.width))
            .frame(minWidth: viewport.width, minHeight: viewport.height, alignment: .center)
            .contentShape(Rectangle())
            .gesture(marqueeGesture(cards: d.placement.cards, sends: d.sendCards, blockers: marqueeBlockers(d),
                                    toCanvas: toCanvas))
    }

    @ViewBuilder
    private func canvas(_ d: SynopticLayout.Diagram) -> some View {
        // The stable names of this build's series, and the '+' shown whatever the hand does (empty series).
        let names = SynopticPlusPresentation.seriesNames(of: root)
        let alwaysShown = Set(d.alwaysVisiblePlusKeys.map { stablePlus($0, names: names) })
        ZStack(alignment: .topLeading) {
            PerceivedCanvas { ctx, _ in draw(ctx, diagram: d) }
                .frame(width: d.canvasSize.width, height: d.canvasSize.height)

            // A consolidated instance: its CONTENT pill hangs in the header row above the frame; the frame's own
            // head is the audio zone (closed instance — a clip on its wave) or the plain Source pill (open stage).
            if let cp = contentPill, let hdr = d.contentHeader {
                contentPillView(cp, rect: CGRect(x: hdr.minX, y: hdr.minY,
                                                 width: min(SynopticLayout.contentPillW, hdr.width),
                                                 height: hdr.height))
                // The edits selector, to the right of the pill: what closing an edit does to the other
                // instances. Visible open or closed (it is also what decides while the object is open).
                if hdr.width > SynopticLayout.contentPillW + SynopticLayout.contentHeaderGap {
                    let x0 = hdr.minX + SynopticLayout.contentPillW + SynopticLayout.contentHeaderGap
                    closeModeSelector(cp, rect: CGRect(x: x0, y: hdr.minY, width: hdr.maxX - x0,
                                                       height: hdr.height))
                }
            }
            if let mz = d.midiZone {
                midiZoneView(mz, slot: d.instrumentSlot)
            } else if let az = d.audioZone, let af = audioFile {
                audioFileZoneView(az, file: af, folded: d.audioZoneFolded)
            } else if let bh = d.busHeadZone {
                BusHeadZoneView(rect: bh, infinite: infinite, loop: loop, received: receivedSends,
                                actions: actions)
            } else {
                pill(L("synoptic.source"), rect: d.sourcePill)
            }
            // The ARA source: the FIRST card out of the 'audio file' frame, ahead of the FX. It is the SOURCE,
            // not an insert — so it sits outside the FX group below (never greyed with a closed consolidated
            // object), cannot be dragged, bypassed, linked or dropped upon, and has no '+' around it.
            if let r = d.araCard, let ara = audioFile?.ara {
                SynopticCardView(
                    plugin: SynopticPlugin(name: ara.name, category: .utility, isEnabled: ara.isEnabled,
                                           formatLabel: "VST3", color: ara.color),
                    isSelected: false,
                    onSelect: {},
                    onOpenEditor: (ara.analysing || !ara.isEnabled) ? nil : actions.onOpenARAEditor,
                    onToggleBypass: { actions.onToggleARABypass?() },
                    onRemove: { actions.onRemoveARA?() },
                    width: r.width,
                    ara: ara
                )
                .position(x: r.midX, y: r.midY)
            }
            if let cz = d.clipZone, let m = mix {
                ClipMixZoneView(rect: cz, mix: m, actions: actions)
            }
            // A recording zone's 'input' zone, above the frame (the stems zone's counterpart).
            if let iz = d.inputZone, let ri = recordInput {
                RecordInputZoneView(rect: iz, input: ri, actions: actions)
            }
            // The object frame's LINE, over the head and the mixer: the whole outline in the object's colour,
            // the two boxes inside it as intro and outro. Deaf to the mouse.
            if let f = d.objectFrame {
                RoundedRectangle(cornerRadius: SynopticLayout.objectFrameCorner)
                    .strokeBorder((frameColor ?? Color.secondary).opacity(0.95),
                                  lineWidth: SynopticLayout.objectFrameLineWidth)
                    .frame(width: f.width, height: f.height)
                    .position(x: f.midX, y: f.midY)
                    .allowsHitTesting(false)
            }
            if let sz = d.stemsZone, let gr = groupRouting {
                GroupRoutingZoneView(rect: sz, routing: gr)
            } else if let sz = d.stemsZone, let stemList = stems {
                StemsZoneView(rect: sz, stems: stemList,
                              onAssign: { actions.onAssignStem?($0) })
            } else {
                pill(L("synoptic.out"), rect: d.outPill)
            }

            // FX (cards, inserts, branches, gains). Source / mix / stems are NOT in this group.
            Group {
            // 'Cable' drop zones: rendered FIRST (hence under the cards) so that dropping a plugin on a
            // branch's axis inserts it there — even an empty parallel branch. A hovered card keeps
            // priority (inserting just before it) since it is drawn on top.
            if let onDrop = actions.onDrop {
                ForEach(d.placement.cableDrops) { z in WithPerceptionTracking {
                    let target = SynopticDropTarget.series(z.seriesID, z.insertIndex)
                    CableDropView(rect: z.rect, previewFrame: z.previewFrame,
                                  outcome: { actions.dropOutcome?(target, $0) },
                                  onDrop: { payload, flags in onDrop(target, payload, flags) },
                                  onSendDrop: actions.onSendDrop.map { f in { payload in f(.place(target), payload) } })
                } }
            }

            // The three fixed slots of the sends (input, pre-fader, post-fader): where a send card can be
            // taken to besides the trunk's own insert points.
            if actions.onSendDrop != nil {
                ForEach(d.sendSlotDrops) { z in WithPerceptionTracking {
                    SendSlotDropView(zone: z, outcome: { actions.sendDropOutcome?(.slot(z.slot)) },
                                     onSendDrop: { payload in actions.onSendDrop?(.slot(z.slot), payload) })
                } }
            }

            // A bin's block: its header card (on/off · name · link badge · ✕) straddling the top of the
            // body. The wire stops at it and starts again at its foot, so it is never laid over it (@see
            // draw). No mix box any more (§B.8): a gain on a bin is a stage dragged out of the bin's '+'.
            ForEach(d.placement.fxBlocks) { b in WithPerceptionTracking {
                FXBlockHeaderView(link: b.link, rect: b.headerRect, pluginCount: b.pluginCount,
                                  actions: actions,
                                  onSelect: { selectedInstrumentID = nil; selection = [b.link.blockID] })
                    .position(x: b.headerRect.midX, y: b.headerRect.midY)
            } }

            ForEach(d.placement.cards) { c in WithPerceptionTracking {
                pluginCard(c, cards: d.placement.cards)
                    .contextMenu {
                        // A parallel branch of this card — of the selected run round it when it is selected
                        // (@see SynopticBranchRun.around). Never for a bin's instance: its block is branched whole.
                        if let branch = actions.onBranch {
                            Button(L("synoptic.menu.createBranch")) { branch(.plugin(c.plugin.id)) }
                                .disabled(c.plugin.inFXBlock)
                                .help(c.plugin.inFXBlock ? L("synoptic.menu.createBranch.refused") : "")
                        }
                        // The width of the main bus: mono / mono→stereo / stereo (only an external plugin has one).
                        if c.plugin.gainStage == nil, let menu = actions.channelMenu?(c.plugin.id) {
                            channelsMenu(menu, plugin: c.plugin.id)
                        }
                        SynopticIsolationMenuItem(plugin: c.plugin.id, actions: actions)
                    }
                    .position(x: c.frame.midX, y: c.frame.midY)
            } }

            // '+' on the wire (§B.2, §B.3): shown while its line is hovered, always in an empty series, and
            // while a drag leaves from it. A CLICK opens the plugin browser (as before); a DRAG asks for the
            // action the user put on its direction — by default a gain stage (right), a parallel branch
            // (down-right) or a send (left) (@see SynopticPlusGesture, PlusShortcutMap), with a ghost under way.
            // Drawn OPAQUE over the wire, which runs through it. Laid after the cable drop zones, so that a
            // shown '+' is what the hand grabs; no `.onDrop` on it (the `CableDropView` under it receives).
            ForEach(d.placement.inserts, id: \.key) { z in WithPerceptionTracking {
                let sk = stablePlus(z.key, names: names)
                let shown = SynopticPlusPresentation.isShown(sk, hovered: hoveredPlus, dragging: plusDrag?.key,
                                                             alwaysVisible: alwaysShown)
                SynopticPlusButton(active: plusDrag?.key == sk,
                                   onChanged: { plusMoved(sk, $0) },
                                   onEnded: { plusReleased(sk, $0) })
                    .help(plusHelp)
                    .opacity(shown ? 1 : 0)
                    .allowsHitTesting(shown)
                    .position(z.center)
            } }

            // The dB gain at the end of each parallel branch (drag ↑/↓).
            ForEach(d.placement.voiceGains) { vg in WithPerceptionTracking {
                GainDbControl(dB: vg.dB, muted: vg.muted,
                              onToggleMute: { actions.onSetVoiceMute?(vg.blockID, vg.voiceIndex, !vg.muted) },
                              onBegin: { actions.onBeginGainEdit?() }) { newDB in
                    actions.onSetVoiceGain?(vg.blockID, vg.voiceIndex, newDB)
                }
                .position(vg.center)
            } }
            // 🗑 removing a branch, to the RIGHT of the gain (offset enough not to overlap the value).
            ForEach(d.placement.voiceGains) { vg in WithPerceptionTracking {
                Button { actions.onRemoveVoice?(vg.blockID, vg.voiceIndex) } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("synoptic.removeBranch"))
                .position(x: vg.center.x + 48, y: vg.center.y)
            } }
            }   // Group FX
            .opacity(fxPassive ? 0.5 : 1)      // plan 2.5: compiled but off, the chain of an empty clip is greyed

            // The '+' on the wire mixer → stems: a send taken after the fader, its only gesture (D2) — a
            // click opens the same "Send to…" menu. Not in the FX group: a closed consolidated object keeps
            // its sends interactive, as it keeps its mix.
            if let p = d.postFaderPlus, actions.sendTargetSections != nil {
                let sk = SynopticStablePlus.postFader
                let shown = SynopticPlusPresentation.isShown(sk, hovered: hoveredPlus, dragging: plusDrag?.key,
                                                             alwaysVisible: alwaysShown)
                SynopticPlusButton(active: plusDrag?.key == sk,
                                   onChanged: { plusMoved(sk, $0) },
                                   onEnded: { plusReleased(sk, $0) })
                    .help(postFaderHelp)
                    .opacity(shown ? 1 : 0)
                    .allowsHitTesting(shown)
                    .position(p.center)
            }

            // The outgoing sends: a COLUMN each, stacked BELOW the stems and wired by the left (the wires are
            // drawn in `draw`), drawn like the object (request 5): the send's plugins as the trunk's own cards,
            // a '+' on each segment of the wire, and the send's LINE at the bottom. Not in the FX group: a closed
            // consolidated object keeps its sends interactive, as it keeps its mix. Laid over the slots' drop
            // bands; outside the trunk's selection, and ignored by the marquee.
            ForEach(d.sendCards) { c in WithPerceptionTracking {
                // The column's drop layer first (under the cards and the line, never their ancestor).
                SendColumnDropView(placement: c, actions: actions)
                SendCardView(send: c.send, actions: actions, order: d.sendCards.map { $0.send.id })
                    .frame(width: c.lineRect.width, height: c.lineRect.height)
                    .position(x: c.lineRect.midX, y: c.lineRect.midY)
                ForEach(c.chain.cards) { card in WithPerceptionTracking {
                    SendChainCardView(card: card, send: c.send, actions: actions)
                        .position(x: card.frame.midX, y: card.frame.midY)
                } }
                // The '+' of the send's mini-chain: shown on hover only (even a plugin-less send's), the
                // canvas' own button — a click = the picker aimed at the send, a drag right = a gain stage.
                ForEach(c.chain.inserts, id: \.key) { z in WithPerceptionTracking {
                    let sk = stablePlus(z.key, names: names)
                    let shown = SynopticPlusPresentation.isShown(sk, hovered: hoveredPlus, dragging: plusDrag?.key,
                                                                 alwaysVisible: alwaysShown)
                    SynopticPlusButton(active: plusDrag?.key == sk,
                                       onChanged: { plusMoved(sk, $0) },
                                       onEnded: { plusReleased(sk, $0) })
                        .help(plusHelp)
                        .opacity(shown ? 1 : 0)
                        .allowsHitTesting(shown)
                        .position(z.center)
                } }
            } }

            // The HANDLES: where each send is taken on the trunk. A handle is grabbed like the line (§B.6):
            // dragged onto another place of the chain it moves where the send is taken (the same payload as
            // the line's, @see sendDragProvider). It sits on the wire just LEFT of the '+' ring it stands for,
            // never under it, and sends taken at one point fan out by their rank (@see SendWire.handleCenter).
            ForEach(d.sendCards) { c in WithPerceptionTracking {
                SendTapDotView(placement: c, rank: SendWire.rank(of: c, in: d.sendCards), actions: actions,
                               onFocus: { focusedSendWire = $0 })
            } }

            // "+ Send to…", at the bottom of the stack of columns: a send made there is post-fader.
            if let b = d.addSendButton, actions.sendTargetSections != nil {
                AddSendButton { actions.presentSendMenu(slot: .end) }
                    .frame(width: b.width, height: b.height)
                    .position(x: b.midX, y: b.midY)
            }

            // The zones round a dragged '+' (one per direction it offers, each with its icon; the one the hand
            // is in lights up), then the ghost of what letting go here would make. Both deaf to the mouse.
            if let drag = plusDrag, let from = plusCenter(drag.key, in: d, names: names),
               let key = currentKey(drag.key, in: d, names: names),
               !SynopticPlusGesture.isClick(drag.translation) {
                let zones = SynopticPlusPresentation.sectors(allowed: d.allowedGestures(for: key), key: key,
                                                            availability, translation: drag.translation, map: plusMap)
                PlusSectorsView(center: from, sectors: zones.sectors, highlighted: zones.highlighted)
                    .frame(width: d.canvasSize.width, height: d.canvasSize.height)
                    .allowsHitTesting(false)
            }
            if let drag = plusDrag, let from = plusCenter(drag.key, in: d, names: names) {
                let raw = currentKey(drag.key, in: d, names: names)
                    .map { d.command(for: $0, translation: drag.translation, map: plusMap) } ?? .none
                SynopticPlusGhostView(from: from, translation: drag.translation,
                                      ghost: SynopticPlusPresentation.ghost(raw: raw, availability,
                                                                            translation: drag.translation))
                    .frame(width: d.canvasSize.width, height: d.canvasSize.height)
                    .allowsHitTesting(false)
            }

            // The marquee under the hand. Drawn last and deaf to the mouse: it is a report of
            // what the gesture is taking, never a surface one can catch.
            if let r = marqueeRect {
                Rectangle()
                    .fill(Color.accentColor.opacity(0.10))
                    .overlay(Rectangle().strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1))
                    .frame(width: r.width, height: r.height)
                    .position(x: r.midX, y: r.midY)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: d.canvasSize.width, height: d.canvasSize.height, alignment: .topLeading)
        // The ONE hover hit test of the '+' (§B.3): an AppKit tracking area deaf to clicks, since a SwiftUI
        // hover on this container goes `.ended` as soon as the pointer enters a card or a zone.
        .overlay(SynopticHoverTracker { point in
            let k = point.flatMap { d.plusTarget(at: $0) }.map { stablePlus($0, names: names) }
            if hoveredPlus != k { hoveredPlus = k }
            let w = point.flatMap { hoveredChannelWire(at: $0, in: d) }
            if hoveredWire != w { hoveredWire = w }
        })
        .contentShape(Rectangle())
        .contextMenu {
            // On a STEREO wire, and only there: which channels the cable carries on (Stereo / Left / Right / Sum),
            // or, on the wire from the audio file, which channels of the file the chain gets.
            switch hoveredWire {
            case .cable(let point, let menu)?:
                if let set = actions.onSetCableChannels { cableChannelMenu(point: point, menu: menu, set: set) }
            case .source(let current)?:
                if let set = actions.onSetSourceChannels { sourceChannelMenu(current: current, set: set) }
            case nil:
                // Creating / joining an FX link lives in the plugin browser alone (its FX link page).
                EmptyView()
            }
        }
    }

    /// The choices a cable offers (Stereo / Left / Right / Sum; Left / Right / Sum only into a one-input
    /// plugin), the one in force ticked.
    @ViewBuilder
    private func cableChannelMenu(point: CablePoint, menu: CableMenu,
                                  set: @escaping (CablePoint, CableChoice) -> Void) -> some View {
        ForEach(menu.offered, id: \.self) { c in WithPerceptionTracking {
            Toggle(Self.cableChoiceLabel(c),
                   isOn: Binding(get: { menu.current == c },
                                 set: { _ in if menu.current != c { set(point, c) } }))
        } }
    }

    /// Both / Left / Right / Sum for the audio file, the current one ticked.
    @ViewBuilder
    private func sourceChannelMenu(current: SourceChannelChoice,
                                   set: @escaping (SourceChannelChoice) -> Void) -> some View {
        ForEach([SourceChannelChoice.both, .left, .right, .sum], id: \.self) { c in WithPerceptionTracking {
            Toggle(Self.sourceChoiceLabel(c),
                   isOn: Binding(get: { current == c }, set: { _ in if current != c { set(c) } }))
        } }
    }

    // MARK: - The '+' (§B.2, §B.3)

    /// Which wave-2 closures this view was given: a gesture whose closure is missing is offered as
    /// "not here" (@see SynopticPlusPresentation.available).
    private var availability: SynopticPlusAvailability {
        let installed = actions.plusPluginInstalled
        return SynopticPlusAvailability(gainStage: actions.onPlusGesture != nil,
                                        sendGainStage: actions.onSendPlusGesture != nil,
                                        branch: actions.onBranch != nil,
                                        send: actions.sendTargetSections != nil,
                                        sendPluginAdd: actions.onSendPluginAdd != nil,
                                        insertPlugin: actions.onPlusInsertPlugin != nil,
                                        sendInsertPlugin: actions.onSendPlusInsertPlugin != nil,
                                        category: actions.onOpenBrowserInCategory != nil,
                                        missingPlugins: Set(plusMap.pluginRefs.filter { !(installed?($0) ?? true) }))
    }

    /// What each direction of a '+' asks for: the user's map (an app preference, @see PlusShortcutStore).
    /// Read while drawing, so a change made in the settings or the plugin browser shows at once.
    private var plusMap: PlusShortcutMap { PlusShortcutStore.shared.map }

    private func stablePlus(_ key: SynopticPlusKey, names: [UUID: String]) -> SynopticStablePlus {
        SynopticPlusPresentation.stable(key, names: names)
    }

    /// The key of THIS build that a stable name stands for (nil = that '+' is gone).
    private func currentKey(_ sk: SynopticStablePlus, in d: SynopticLayout.Diagram,
                            names: [UUID: String]) -> SynopticPlusKey? {
        switch sk {
        case .postFader:
            return d.postFaderPlus?.key
        case .sendChain(let aux, let i):
            return d.sendInsert(.sendChain(aux: aux, index: i))?.key
        case .series:
            return d.placement.inserts.first { stablePlus($0.key, names: names) == sk }?.key
        }
    }

    private func plusCenter(_ sk: SynopticStablePlus, in d: SynopticLayout.Diagram,
                            names: [UUID: String]) -> CGPoint? {
        guard let key = currentKey(sk, in: d, names: names), let r = d.plusRect(for: key) else { return nil }
        return CGPoint(x: r.midX, y: r.midY)
    }

    private func plusMoved(_ sk: SynopticStablePlus, _ translation: CGSize) {
        if plusDrag?.key == sk {
            plusDrag?.translation = translation
        } else {
            plusDrag = PlusDrag(key: sk, translation: translation)
        }
    }

    /// The hand lets go of a '+': what the gesture asked for, on the graph AS IT IS NOW (rebuilt since the
    /// press, perhaps — the stable name finds the same '+' again).
    private func plusReleased(_ sk: SynopticStablePlus, _ translation: CGSize) {
        plusDrag = nil
        let d = diagram(available: nil)   // what a '+' does hangs on its series, not on the widths
        let names = SynopticPlusPresentation.seriesNames(of: root)
        guard let key = currentKey(sk, in: d, names: names) else { return }
        perform(SynopticPlusPresentation.available(d.command(for: key, translation: translation, map: plusMap),
                                                   availability))
    }

    /// The command of a '+' carried out through `SynopticActions` (@see SynopticPlusCommand for the table).
    private func perform(_ command: SynopticPlusCommand) {
        switch command {
        case .none:
            break
        case .openBrowser(let key):
            switch key {
            case .series(let s, let i):     actions.onInsertSeries(s, i)
            case .sendChain(let aux, let i): actions.onSendPluginAdd?(aux, i)
            case .postFader:                actions.presentSendMenu(slot: .end)
            }
        case .insertGainStage(let key, let face):
            let result: PlusGestureResult = face == .gain ? .gain : .gainPanMute
            switch key {
            case .series(let s, let i):     actions.onPlusGesture?(s, i, result)
            case .sendChain(let aux, let i): actions.onSendPlusGesture?(aux, i, result)
            case .postFader:                break
            }
        case .branch(let key):
            if case .series(let s, let i) = key { actions.onBranch?(.plus(seriesID: s, index: i)) }
        case .send(let slot):
            actions.presentSendMenu(slot: slot)
        case .insertPlugin(let key, let ref):
            switch key {
            case .series(let s, let i):      actions.onPlusInsertPlugin?(s, i, ref)
            case .sendChain(let aux, let i): actions.onSendPlusInsertPlugin?(aux, i, ref)
            case .postFader:                 break
            }
        case .openBrowserInCategory(let key, let category):
            actions.onOpenBrowserInCategory?(key, category)
        }
    }

    /// The diagram of the current values: what `body` lays, and what a release is resolved against.
    /// `available` = the visible width the content spreads in (I-PLG-22).
    private func diagram(available: CGFloat?) -> SynopticLayout.Diagram {
        SynopticLayout.diagram(for: root,
                               midi: isMIDI, audioFile: audioFile != nil,
                               araCardWidth: audioFile?.ara.map { SynopticLayout.araCardWidth(name: $0.name) }, mix: mix != nil,
                               stems: stems != nil || groupRouting != nil,
                               input: recordInput != nil,
                               sends: sends, sendsEnabled: canSend, receivedRows: receivedSends.count,
                               infiniteOption: infinite != nil, tempoRow: ownTempo?.isOn == true,
                               // The frame is an OBJECT's (D7): a host with a mixer — never a stem / the Main.
                               objectFrame: mix != nil,
                               // The session's fold of the clip options (§B.7, folded by default).
                               clipOptionsExpanded: SynopticUIState.shared.clipOptionsExpanded,
                               contentHeader: contentPill != nil,
                               available: available)
    }

    /// A '+''s tooltip: the click alone, and where the channels are chosen (request of 20 October 2026: the
    /// list of every drag direction hid the chain). The drags themselves are unchanged.
    private var plusHelp: String {
        L("synoptic.plus.help.click") + "\n" + L("synoptic.plus.help.rightClick")
    }

    /// The post-fader '+''s tooltip: a click, or a drag in the direction (and at the level) the map gives the
    /// send, if any.
    private var postFaderHelp: String {
        guard let s = plusMap.slot(of: .send) else { return L("synoptic.plus.postFader.help.click") }
        let label = PlusShortcutText.directionLabel(s.direction)
        return s.level == .far ? L("synoptic.plus.postFader.help.far", label) : L("synoptic.plus.postFader.help", label)
    }

    /// Where the marquee may not start: what has a gesture of its own there.
    private func marqueeBlockers(_ d: SynopticLayout.Diagram) -> [CGRect] {
        var r = d.placement.fxBlocks.map(\.headerRect)
        r += d.sendCards.map(\.frame)
        r += d.placement.inserts.map(\.plusRect)
        if let p = d.postFaderPlus { r.append(p.plusRect) }
        r += d.sendCards.map { SendWire.handleRect(of: $0, rank: SendWire.rank(of: $0, in: d.sendCards)) }
        return r
    }

    /// A plugin card of the chain. A GAIN STAGE (§B.4) is laid by the same view (its face is the card's,
    /// @see SynopticPlugin.gainStage) but has no editor to open, and no bypass (D2).
    @ViewBuilder
    private func pluginCard(_ c: SynopticLayout.CardPlacement, cards: [SynopticLayout.CardPlacement]) -> some View {
        let isStage = c.plugin.gainStage != nil
        SynopticCardView(
            plugin: c.plugin,
            isSelected: selection.contains(c.plugin.id),
            onSelect: { clickCard(c.plugin.id, cards: cards) },
            onOpenEditor: isStage ? nil : actions.onOpenEditor.map { _ in { openEditorFromCard(c.plugin.id) } },
            onToggleBypass: { if !isStage { actions.onToggleBypass(c.plugin.id) } },
            onRemove: { actions.onRemove(c.plugin.id) },
            dragProvider: actions.dragProvider.map { f in { f(c.plugin.id) } },
            dragCount: selection.contains(c.plugin.id) ? selection.count : 1,
            dropOutcome: { actions.dropOutcome?(.beforeCard(c.plugin.id), $0) },
            onDropPlugin: actions.onDrop.map { f in { payload, flags in f(.beforeCard(c.plugin.id), payload, flags) } },
            onDropSend: actions.onSendDrop.map { f in { payload in f(.place(.beforeCard(c.plugin.id)), payload) } },
            sidechainBadge: isStage ? nil : actions.sidechainBadge?(c.plugin.id),
            monoFoldWarning: !isStage && widthFlow.stereoFoldedByMono.contains(c.plugin.id),
            // A gain stage's faces read and write their values through the bound view (@see
            // SynopticGainStageControls); a plugin card ignores it.
            actions: actions,
            width: c.frame.width
        )
    }

    /// The "Channels" submenu of a card: the three variants, the current one ticked, the ones this plugin
    /// cannot take (or any, while playback runs) greyed. A hint says why, or that the change reaches the
    /// plugin's linked instances too.
    @ViewBuilder
    private func channelsMenu(_ m: ChannelMenuState, plugin id: UUID) -> some View {
        Menu(L("synoptic.menu.channels")) {
            ForEach(m.entries, id: \.variant) { e in WithPerceptionTracking {
                // A Toggle, not a Label with a "checkmark" image: macOS menus drop a Label's image, so the
                // current format was never shown. The toggle's state is the native menu-item tick.
                Toggle(Self.variantTitle(e.variant), isOn: Binding(
                    get: { e.isCurrent },
                    set: { _ in if !e.isCurrent { actions.onSetChannelVariant?(id, e.variant) } }))
                .disabled(!e.supported || m.blockedByRecording)
            } }
            if m.blockedByRecording || m.linkedCount > 0 || !m.exact {
                Divider()
                if m.blockedByRecording { Text(L("synoptic.menu.channels.recording")) }
                if m.linkedCount > 0 { Text(L("synoptic.menu.channels.linked", m.linkedCount)) }
                if !m.exact { Text(L("synoptic.menu.channels.approximate")) }
            }
        }
    }

    private static func variantTitle(_ v: ChannelVariant) -> String {
        switch v {
        case .mono:       return L("synoptic.menu.channels.mono")
        case .monoStereo: return L("synoptic.menu.channels.monoStereo")
        case .stereo:     return L("synoptic.menu.channels.stereo")
        }
    }

    // MARK: - Choosing cards

    /// A click on a card, modifiers resolved. It happens HERE and not in the view-model because
    /// ⇧ is GEOMETRIC (@see SynopticMarquee.boundingBox) and the frames only exist in this
    /// build's layout. The flags are read off `NSEvent` at the moment of the click, the same way
    /// the timeline's tap handler reads them — SwiftUI's tap carries none.
    private func clickCard(_ id: UUID, cards: [SynopticLayout.CardPlacement]) {
        let flags = NSEvent.modifierFlags
        selectedInstrumentID = nil
        if flags.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else if flags.contains(.shift) {
            selection = Set(SynopticMarquee.boundingBox(of: selection, extendedTo: id,
                                                        cards: marqueeCards(cards)))
        } else {
            // Remembered for the double click that may follow (@see openEditorFromCard).
            collapsedSelection = (selection.count > 1 && selection.contains(id))
                ? (selection, ProcessInfo.processInfo.systemUptime) : nil
            selection = [id]
        }
    }

    /// The double click on a card's name. A card that belongs to a MULTIPLE selection opens the
    /// editors of the whole selection — the selection as it was BEFORE the first click of this
    /// double click collapsed it, which is then given back. A card outside it opens its own alone.
    private func openEditorFromCard(_ id: UUID) {
        var group = selection
        if let c = collapsedSelection, c.ids.contains(id),
           ProcessInfo.processInfo.systemUptime - c.at <= NSEvent.doubleClickInterval + 0.2 {
            group = c.ids
            selection = c.ids
        }
        collapsedSelection = nil
        if group.count > 1, group.contains(id), let many = actions.onOpenEditors {
            many(id, group)
        } else {
            actions.onOpenEditor?(id)
        }
    }

    /// The rectangle being drawn, in the canvas's own coordinates (the cards' frames live there
    /// too). nil = no marquee under way.
    private var marqueeRect: CGRect? {
        guard let o = marqueeOrigin, let c = marqueeCurrent else { return nil }
        return CGRect(x: min(o.x, c.x), y: min(o.y, c.y),
                      width: abs(c.x - o.x), height: abs(c.y - o.y))
    }

    /// The marquee. Three things are decided ONCE, at the first pixel, and never again for the
    /// rest of the gesture:
    ///
    ///  • whether there is a marquee at all — a drag that STARTS on a card is that card's own
    ///    (reorder, move, copy), and a container gesture that stole it would make the chain
    ///    unorderable; so is one that starts on a bin's header card or mix box (the header's drag
    ///    moves the block, the mix box's boxes are dragged for their value). The test is the frames,
    ///    which this view has and AppKit has not (@see SynopticMarquee.startsMarquee);
    ///  • what the modifiers mean — ⇧ adds to what was already taken, ⌘ flips it, neither
    ///    replaces it. Read at the start, because a hand that lets go of ⇧ mid-drag is resting a
    ///    finger, not changing its mind;
    ///  • what was already selected (`marqueeBase`), so that widening AND narrowing the rectangle
    ///    both recompute from the same ground instead of piling up.
    ///
    /// The gesture's own points are those of the SURFACE it is laid on (the canvas AND the room round it);
    /// `toCanvas` brings them into the canvas's, where the cards, the blockers and the rectangle drawn
    /// all live. A point in the margin comes out negative, and that is a perfectly good place to begin.
    private func marqueeGesture(cards: [SynopticLayout.CardPlacement], sends: [SynopticLayout.SendCardPlacement],
                                blockers: [CGRect],
                                toCanvas: @escaping (CGPoint) -> CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { g in
                if marqueeOrigin == nil {
                    guard SynopticMarquee.startsMarquee(at: toCanvas(g.startLocation), cards: marqueeCards(cards),
                                                        blockers: blockers) else { return }
                    let flags = NSEvent.modifierFlags
                    marqueeAdds = flags.contains(.shift)
                    marqueeFlips = flags.contains(.command)
                    marqueeBase = (marqueeAdds || marqueeFlips) ? selection : []
                    marqueeSendBase = (marqueeAdds || marqueeFlips)
                        ? Set(sends.map(\.id).filter { actions.sendCardSelected?($0) ?? false }) : []
                    marqueeOrigin = toCanvas(g.startLocation)
                }
                marqueeCurrent = toCanvas(g.location)
                applyMarquee(cards: cards, sends: sends)
            }
            .onEnded { _ in
                if marqueeOrigin != nil { applyMarquee(cards: cards, sends: sends) }
                marqueeOrigin = nil
                marqueeCurrent = nil
                marqueeBase = []
                marqueeSendBase = []
            }
    }

    /// The placements stripped down to what the geometry needs — an id and a rectangle. It is
    /// what lets `SynopticMarquee` know nothing of views, plugins or layout.
    private func marqueeCards(_ cards: [SynopticLayout.CardPlacement]) -> [SynopticMarquee.Card] {
        cards.map { SynopticMarquee.Card(id: $0.plugin.id, frame: $0.frame) }
    }

    /// Plugin cards and send cards are two selections that exclude each other (@see
    /// EditViewModel.setSendSelection): a rectangle that touches no plugin card but some send lines selects
    /// those sends — the plugins' own rule (touching, ⇧ adds, ⌘ flips) — and any plugin card it touches wins.
    private func applyMarquee(cards: [SynopticLayout.CardPlacement], sends: [SynopticLayout.SendCardPlacement]) {
        guard let r = marqueeRect else { return }
        let caught = Set(SynopticMarquee.touching(r, cards: marqueeCards(cards)))
        let caughtSends = Set(SynopticMarquee.touching(r, cards: sends.map {
            SynopticMarquee.Card(id: $0.id, frame: $0.lineRect) }))
        if caught.isEmpty, !caughtSends.isEmpty, let setSends = actions.onSetSendSelection {
            if marqueeFlips {
                setSends(marqueeSendBase.symmetricDifference(caughtSends))
            } else if marqueeAdds {
                setSends(marqueeSendBase.union(caughtSends))
            } else {
                setSends(caughtSends)
            }
            return
        }
        if marqueeFlips {
            selection = marqueeBase.symmetricDifference(caught)
        } else if marqueeAdds {
            selection = marqueeBase.union(caught)
        } else {
            selection = caught
        }
        if !selection.isEmpty { selectedInstrumentID = nil }
    }

    // MARK: Source / Out pills

    /// The CONTENT pill of a consolidated instance: a violet waveform icon and the definition's name.
    /// Double click = open the content for editing / validate it when it is open.
    private func contentPillView(_ cp: SynopticContentPill, rect: CGRect) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "waveform.circle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.purple)
            Text(L("synoptic.consolidate.content", cp.name))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 8)
        .frame(width: rect.width, height: rect.height)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.purple.opacity(cp.isOpen ? 0.14 : 0.06))
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor))))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(Color.purple.opacity(cp.isOpen ? 0.7 : 0.35), lineWidth: cp.isOpen ? 1 : 0.5))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture(count: 2) { actions.onToggleContent?() }
        .help(L(cp.isOpen ? "synoptic.consolidate.contentOpen" : "synoptic.consolidate.contentHelp"))
        .position(x: rect.midX, y: rect.midY)
    }

    // Literal keys, one per case (a key built from the raw value would hide from `xcstrings.py orphans`).
    private static func closeModeLabel(_ mode: ConsolidateCloseMode) -> String {
        switch mode {
        case .ask:       return L("synoptic.consolidate.closeMode.ask")
        case .propagate: return L("synoptic.consolidate.closeMode.propagate")
        case .variant:   return L("synoptic.consolidate.closeMode.variant")
        }
    }
    private static func closeModeHelp(_ mode: ConsolidateCloseMode) -> String {
        switch mode {
        case .ask:       return L("synoptic.consolidate.closeMode")
        case .propagate: return L("synoptic.consolidate.closeMode.propagate.help")
        case .variant:   return L("synoptic.consolidate.closeMode.variant.help")
        }
    }

    /// The 3-position selector of what closing an edit does to the other instances: Ask / Everywhere /
    /// Variant. A setting of the consolidated object, not of this instance.
    private func closeModeSelector(_ cp: SynopticContentPill, rect: CGRect) -> some View {
        let modes = ConsolidateCloseMode.allCases
        return HStack(spacing: 2) {
            ForEach(modes, id: \.self) { mode in
                closeModeSegment(mode, on: cp.closeMode == mode,
                                 enabled: cp.hasOtherInstances)
            }
        }
        .padding(2)
        .frame(width: rect.width, height: rect.height)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.purple.opacity(0.35), lineWidth: 0.5))
        .position(x: rect.midX, y: rect.midY)
    }

    private func closeModeSegment(_ mode: ConsolidateCloseMode, on: Bool, enabled: Bool) -> some View {
        let label = Self.closeModeLabel(mode)
        let tint: Color = on ? .purple : .secondary
        let fill: Color = on ? Color.purple.opacity(0.16) : Color.clear
        let shape = RoundedRectangle(cornerRadius: 4)
        return Text(label)
            .font(.system(size: 10, weight: on ? .semibold : .regular))
            .foregroundStyle(tint)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(fill))
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.5)
            .onTapGesture { if enabled { actions.onSetCloseMode?(mode) } }
            // The whole selector is greyed with one sentence (the same on all three segments, so
            // whichever one the pointer rests on says it).
            .help(enabled ? Self.closeModeHelp(mode) : L("synoptic.consolidate.closeMode.disabled"))
            .accessibilityLabel(label)
            .accessibilityAddTraits(on ? [.isButton, .isSelected] : [.isButton])
            .accessibilityHint(enabled ? "" : L("synoptic.consolidate.closeMode.disabled"))
    }

    private func pill(_ text: String, rect: CGRect) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .frame(width: rect.width, height: rect.height)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.3), lineWidth: 0.5))
            .position(x: rect.midX, y: rect.midY)
    }

    /// The 'MIDI' zone at the head of the chain (a MIDI clip): a titled box holding the instrument
    /// card, or a '+' button if no instrument is assigned.
    @ViewBuilder
    private func midiZoneView(_ rect: CGRect, slot: CGRect?) -> some View {
        ZStack(alignment: .top) {
            // OPAQUE: the zone straddles the object frame's top edge (§B.5), which must not show through.
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.accentColor.opacity(0.06))
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor.opacity(0.4), lineWidth: 1))
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)

            Text(L("synoptic.midi"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .position(x: rect.midX, y: rect.minY + 11)

            if let lp = loop {
                Button { actions.onToggleLoop?() } label: {
                    Image(systemName: "repeat")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(lp.isOn ? Color.accentColor : Color.secondary)
                        .padding(4)
                        .background(Circle()
                            .fill((lp.isOn ? Color.accentColor : Color.secondary).opacity(lp.isOn ? 0.18 : 0.10)))
                }
                .buttonStyle(.plain)
                .help(L("synoptic.loop"))
                .position(x: rect.maxX - 14, y: rect.minY + 11)
            }

            // A GROUP's head is this zone too, so the 'infinite' option it used to carry sits here, beside the loop.
            if let inf = infinite {
                Button { actions.onToggleInfinite?() } label: {
                    Image(systemName: "infinity")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(inf.isOn ? Color.accentColor : Color.secondary)
                        .padding(4)
                        .background(Circle()
                            .fill((inf.isOn ? Color.accentColor : Color.secondary).opacity(inf.isOn ? 0.18 : 0.10)))
                }
                .buttonStyle(.plain)
                .help(L("synoptic.infinite.help", inf.kindLabel))
                .position(x: rect.maxX - (loop != nil ? 40 : 14), y: rect.minY + 11)
            }

            if let own = ownTempo {
                Button { actions.onToggleOwnTempo?() } label: {
                    Image(systemName: "metronome")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(own.isOn ? Color.accentColor : Color.secondary)
                        .padding(4)
                        .background(Circle()
                            .fill((own.isOn ? Color.accentColor : Color.secondary).opacity(own.isOn ? 0.18 : 0.10)))
                }
                .buttonStyle(.plain)
                .disabled(own.refusal != nil)
                .opacity(own.refusal != nil ? 0.4 : 1)
                .help(own.refusal ?? L("tempo.own.help"))
                .accessibilityLabel(L("tempo.own"))
                .position(x: rect.maxX - 14 - (loop != nil ? 26 : 0) - (infinite != nil ? 26 : 0), y: rect.minY + 11)
                if own.isOn {
                    OwnTempoRow(own: own, onTempo: { actions.onOwnTempo?($0) }, onSignature: { actions.onOwnSignature?($0, $1) },
                                onOtherSignature: { actions.onOwnOtherSignature?() })
                        .position(x: rect.midX, y: rect.minY + 22 + SynopticLayout.tempoRowH / 2)
                }
            }

            if let slot {
                if !midiInstruments.isEmpty {
                    // Several instruments play IN PARALLEL: their cards share the slot side by side, and a small
                    // '+' in the zone's corner adds one more (@see EditViewModel.addInstrument).
                    let n = CGFloat(midiInstruments.count), gap: CGFloat = 4
                    let share = (slot.width - gap * (n - 1)) / n
                    // A card takes of its share what its name needs; the row of them stays centred.
                    let widths = midiInstruments.map { min(share, SynopticLayout.wholeCardWidth(for: $0)) }
                    let left = slot.midX - (widths.reduce(0, +) + gap * (n - 1)) / 2
                    ForEach(Array(midiInstruments.enumerated()), id: \.element.id) { i, inst in
                        let w = widths[i]
                        SynopticCardView(
                            plugin: inst,
                            isSelected: selectedInstrumentID == inst.id,
                            onSelect: { selectedInstrumentID = inst.id; selection = [] },
                            onOpenEditor: actions.onOpenInstrumentEditor.map { f in { f(inst.id) } },
                            onToggleBypass: { actions.onToggleInstrumentBypass?(inst.id) },
                            onRemove: { actions.onRemoveInstrument?(inst.id) },
                            // The same drag handle as the FX cards: the name. Dropped on another MIDI
                            // clip in the timeline, the instrument takes the instrument slot there
                            // (⌥ = a copy) — @see EditViewModel.transferInstrument.
                            dragProvider: actions.dragProvider.map { f in { f(inst.id) } },
                            // An instrument let go on the filled slot takes the place of these (the card's
                            // own drop layer: a drop on a drag source's ancestor is not delivered).
                            dropOutcome: { actions.instrumentSlotDropOutcome?($0) ?? nil },
                            onDropPlugin: instrumentSlotRefusal == nil ? actions.onInstrumentSlotDrop : nil,
                            actions: actions,
                            width: w
                        )
                        .contextMenu { SynopticIsolationMenuItem(plugin: inst.id, actions: actions) }
                        .frame(width: w, height: slot.height)
                        .position(x: left + widths[..<i].reduce(0, +) + CGFloat(i) * gap + w / 2, y: slot.midY)
                    }
                    if instrumentSlotRefusal == nil {
                        Button { actions.onAddInstrument?() } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Color.secondary)
                                .padding(4)
                                .background(Circle().fill(Color.secondary.opacity(0.10)))
                        }
                        .buttonStyle(.plain)
                        .help(L("synoptic.addInstrument.parallel"))
                        .position(x: rect.minX + 14, y: rect.minY + 11)
                    }
                } else {
                    let closed = instrumentSlotRefusal != nil
                    Button { actions.onAddInstrument?() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: instrumentWarning && !closed ? "exclamationmark.triangle" : "plus")
                                .foregroundStyle(instrumentWarning && !closed ? Color.orange : Color.secondary)
                            Text(L("synoptic.instrument"))
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: SynopticLayout.cardW, height: slot.height)
                        .background(RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(instrumentSlotTargeted
                                            ? Color.accentColor
                                            : (instrumentWarning && !closed ? Color.orange : Color.secondary).opacity(0.5),
                                          style: StrokeStyle(lineWidth: instrumentSlotTargeted ? 2 : 1, dash: [3, 3])))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(closed)
                    .opacity(closed ? 0.5 : 1)
                    .help(instrumentSlotRefusal
                          ?? (instrumentWarning ? L("synoptic.input.instrument.warning") : L("synoptic.addInstrument")))
                    // An instrument dropped on the empty slot (laid BEFORE `.position`, which would otherwise
                    // widen the target to the whole zone). A closed slot (the group rule) accepts nothing: with
                    // no type to accept, no drop is ever offered to it.
                    .onDrop(of: closed ? [] : [UTType.plainText],
                            delegate: PluginDropDelegate(
                                isTargeted: $instrumentSlotTargeted,
                                hintKey: "instrumentSlot:\(instrumentSlotHintID.uuidString)",
                                outcome: { actions.instrumentSlotDropOutcome?($0) ?? nil },
                                onDrop: { payload, flags in actions.onInstrumentSlotDrop?(payload, flags) }))
                    .position(x: slot.midX, y: slot.midY)
                }
            }
        }
    }

    /// The 'audio file' zone at the head of the chain (an audio clip): speed / semitones / bpm.
    private func audioFileZoneView(_ rect: CGRect, file: SynopticAudioFile, folded: Bool) -> some View {
        AudioFileZoneView(rect: rect, file: file, actions: actions, folded: folded)
    }

    // MARK: Canvas drawing (backing areas, cables, split/merge nodes)

    /// Half the distance between the two wires of a stereo signal (wide enough to read two wires, request of
    /// 20 October 2026), and the size of the cross that ends a channel left out.
    private static let wirePairHalfGap: CGFloat = 4.5
    private static let wireCrossHalf: CGFloat = 2.6

    /// What one cable is drawn with: one path per wire, the crosses ending a channel left out, the dots where
    /// two channels are summed, and where its arrowheads go (one per wire arriving).
    private struct WireStrokes {
        var paths: [Path] = []
        var crosses: [CGPoint] = []
        var dots: [CGPoint] = []
        var arrowXs: [CGFloat] = []
    }

    /// The wires of one cable: mono = one, stereo = two side by side. Only a STRAIGHT cable (connector / plain)
    /// changes width along its length — the one that runs into a card or leaves the file always is: the two
    /// wires of a SUM bend together and go on as one (a dot where they meet); a PICK takes one of them on as
    /// one wire while the other stops short with a small cross; a SPLIT parts one wire into two. The change
    /// sits in the middle third of the cable, so the end that reaches a card is already the new width.
    private static func wireStrokes(_ cable: SynopticLayout.Cable, look: WireLook?) -> WireStrokes {
        let a = cable.from, b = cable.to
        let straight = cable.style == .connector || cable.style == .plain
        func line(_ pts: [CGPoint]) -> Path {
            var p = Path()
            p.move(to: pts[0])
            for q in pts.dropFirst() { p.addLine(to: q) }
            return p
        }
        func curve(dx: CGFloat) -> Path {
            var p = Path()
            let f = CGPoint(x: a.x + dx, y: a.y), t = CGPoint(x: b.x + dx, y: b.y)
            p.move(to: f)
            if straight {
                p.addLine(to: t)
            } else {
                // A vertical flow: the fork/merge curve bends vertically (control points on midY).
                let midY = (f.y + t.y) / 2
                p.addCurve(to: t, control1: CGPoint(x: f.x, y: midY), control2: CGPoint(x: t.x, y: midY))
            }
            return p
        }
        let g = wirePairHalfGap
        var out = WireStrokes()
        guard let look else {
            out.paths = [curve(dx: 0)]; out.arrowXs = [b.x]
            return out
        }
        let len = b.y - a.y
        // A choice written on the cable that the next plugin then spreads over its pair again needs both
        // changes on one segment: the first in its first half, the second in its last.
        let both = look.splitsAfter
        let j0 = a.y + len * (both ? 0.12 : 0.3), j1 = a.y + len * (both ? 0.38 : 0.65)    // the bend starts / the width has changed
        let k0 = a.y + len * 0.55, k1 = a.y + len * 0.85    // the second change (a split), when there is one
        let changes = straight && len > 8
        /// The single wire a sum / a pick leaves: down to the segment's end, or down to the split of a plugin
        /// that takes a pair.
        func tail(from top: CGPoint) {
            if both {
                out.paths.append(line([top, CGPoint(x: b.x, y: k0)]))
                for dx in [-g, g] {
                    out.paths.append(line([CGPoint(x: b.x, y: k0), CGPoint(x: b.x + dx, y: k1), CGPoint(x: b.x + dx, y: b.y)]))
                }
                out.dots.append(CGPoint(x: b.x, y: k0))
                out.arrowXs = [b.x - g, b.x + g]
            } else {
                out.paths.append(line([top, b]))
                out.arrowXs = [b.x]
            }
        }
        switch look.shape {
        case .sum where changes:
            for dx in [-g, g] {
                out.paths.append(line([CGPoint(x: a.x + dx, y: a.y), CGPoint(x: a.x + dx, y: j0), CGPoint(x: b.x, y: j1)]))
            }
            out.dots = [CGPoint(x: b.x, y: j1)]
            tail(from: CGPoint(x: b.x, y: j1))
        case .pick(let keep) where changes:
            let kept: CGFloat = keep == .left ? -g : g
            out.paths.append(line([CGPoint(x: a.x + kept, y: a.y), CGPoint(x: a.x + kept, y: j0),
                                   CGPoint(x: b.x, y: j1)]))
            let cut = CGPoint(x: a.x - kept, y: j0)
            out.paths.append(line([CGPoint(x: a.x - kept, y: a.y), cut]))
            out.crosses = [cut]
            tail(from: CGPoint(x: b.x, y: j1))
        case .split where changes:
            out.paths.append(line([a, CGPoint(x: a.x, y: j0)]))
            for dx in [-g, g] {
                out.paths.append(line([CGPoint(x: a.x, y: j0), CGPoint(x: b.x + dx, y: j1), CGPoint(x: b.x + dx, y: b.y)]))
            }
            out.dots = [CGPoint(x: a.x, y: j0)]
            out.arrowXs = [b.x - g, b.x + g]
        default:
            if look.count >= 2 {
                out.paths = [curve(dx: -g), curve(dx: g)]
                out.arrowXs = [b.x - g, b.x + g]
            } else {
                out.paths = [curve(dx: 0)]
                out.arrowXs = [b.x]
            }
        }
        return out
    }

    private static func cableChoiceLabel(_ c: CableChoice) -> String {
        switch c {
        case .stereo: return L("synoptic.wire.cable.stereo")
        case .left:   return L("synoptic.wire.cable.left")
        case .right:  return L("synoptic.wire.cable.right")
        case .sum:    return L("synoptic.wire.cable.sum")
        }
    }

    private static func sourceChoiceLabel(_ c: SourceChannelChoice) -> String {
        switch c {
        case .both:  return L("synoptic.wire.source.both")
        case .left:  return cableChoiceLabel(.left)
        case .right: return cableChoiceLabel(.right)
        case .sum:   return cableChoiceLabel(.sum)
        }
    }

    /// The wire under the pointer that has a channel menu (the ONE hover tracker reports the point): a STEREO
    /// cable — every cable point of the chain, in a series, a branch or a bin — or the one leaving a stereo
    /// audio file, within 9 pt of its axis (the two wires of a pair are 9 pt apart). A mono cable has none.
    private func hoveredChannelWire(at p: CGPoint, in d: SynopticLayout.Diagram) -> HoveredWire? {
        guard !widthFlow.isEmpty else { return nil }
        for cable in d.placement.cables {
            guard let look = widthFlow.look(cable.carries) else { continue }
            let f = cable.from, t = cable.to
            let minY = min(f.y, t.y) - 2, maxY = max(f.y, t.y) + 2
            guard p.y >= minY, p.y <= maxY, abs(p.x - (f.x + t.x) / 2) <= 9 else { continue }
            if let c = look.sourceChoice { return .source(current: c) }
            guard let point = cable.point else { continue }
            // The head of a stereo audio clip's chain is the file's own choice: one menu there.
            if point == widthFlow.fileLevelPoint, let c = widthFlow.sourceChoice { return .source(current: c) }
            if let menu = widthFlow.menuAt[point] { return .cable(point: point, menu: menu) }
        }
        return nil
    }

    private func draw(_ ctx: GraphicsContext, diagram d: SynopticLayout.Diagram) {
        // The object's FRAME (§B.5): its FILL here, UNDER everything; its line is laid ABOVE the head and the
        // mixer (@see objectFrameLine), whose outer outline it is.
        if let f = d.objectFrame {
            let color = frameColor ?? Color.secondary
            let path = Path(roundedRect: SynopticLayout.objectFrameStrokeRect(f),
                            cornerRadius: SynopticLayout.objectFrameCorner)
            ctx.fill(path, with: .color(color.opacity(0.10)))
        }

        for s in d.placement.scopes.sorted(by: { $0.depth < $1.depth }) {
            let path = Path(roundedRect: s.rect, cornerRadius: 10)
            ctx.fill(path, with: .color(Color.gray.opacity(0.06 + Double(s.depth) * 0.05)))
        }

        // A bin's block: its colour round its series (dashed once the host has left the bin). The BODY
        // alone: the header card that straddles its top edge is a view of its own, opaque, laid over it.
        for b in d.placement.fxBlocks {
            let path = Path(roundedRect: b.bodyRect, cornerRadius: SynopticLayout.fxBodyCorner)
            ctx.fill(path, with: .color(b.link.color.opacity(b.link.isEnabled ? 0.16 : 0.06)))
            // OFF = the same frame dimmed as its header is (×0.6), so the two edges meet in one colour.
            let edge = (b.link.isDetached ? 0.6 : 0.95) * (b.link.isEnabled ? 1 : 0.6)
            ctx.stroke(path, with: .color(b.link.color.opacity(edge)),
                       style: StrokeStyle(lineWidth: 1.5, dash: b.link.isDetached ? [4, 3] : []))
        }

        for cable in d.placement.cables {
            let isGhost = cable.style == .ghost
            // Mono = one wire, stereo = two well apart; a sum JOINS the two into one, a channel left out STOPS
            // short with a cross, a mono signal into a stereo input SPLITS — all three in orange. A cable whose
            // width is not known here keeps the single neutral line.
            let look = isGhost ? nil : widthFlow.look(cable.carries, pick: cable.drawsPick ? cable.point : nil)
            let orange = look?.isOrange ?? false
            let color = (orange ? Color.orange : Color.secondary).opacity(isGhost ? 0.4 : (orange ? 0.95 : 0.7))
            let width: CGFloat = isGhost ? 1 : (look == nil ? 1.5 : 1.2)
            let strokes = Self.wireStrokes(cable, look: look)
            let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: isGhost ? [3, 3] : [])
            for path in strokes.paths { ctx.stroke(path, with: .color(color), style: style) }
            for c in strokes.crosses {
                let h = Self.wireCrossHalf
                var x = Path()
                x.move(to: CGPoint(x: c.x - h, y: c.y - h)); x.addLine(to: CGPoint(x: c.x + h, y: c.y + h))
                x.move(to: CGPoint(x: c.x + h, y: c.y - h)); x.addLine(to: CGPoint(x: c.x - h, y: c.y + h))
                ctx.stroke(x, with: .color(color), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            }
            for p in strokes.dots {
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 2, y: p.y - 2, width: 4, height: 4)), with: .color(color))
            }
            if cable.style == .connector || cable.style == .fork {
                // An arrowhead pointing DOWN (the vertical direction of the signal), one per wire arriving: two
                // narrower ones for a stereo pair.
                let pair = strokes.arrowXs.count > 1
                let hw: CGFloat = pair ? 3 : 4, hh: CGFloat = pair ? 5 : 6
                for x in strokes.arrowXs {
                    var head = Path()
                    head.move(to: CGPoint(x: x - hw, y: cable.to.y - hh))
                    head.addLine(to: CGPoint(x: x, y: cable.to.y))
                    head.addLine(to: CGPoint(x: x + hw, y: cable.to.y - hh))
                    ctx.stroke(head, with: .color((orange ? Color.orange : Color.secondary).opacity(orange ? 0.95 : 0.7)),
                               style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
            }
        }

        for p in d.placement.dots {
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)),
                     with: .color(Color.secondary.opacity(0.8)))
        }

        // The sends' wires (§B.6): from the tap point on the trunk, out to the LEFT of the frame, down the
        // send's own gutter, in at the column's top and down it — the geometry and the stroke are lot L7's
        // (@see SendWire.draw, asserted by tools/test_synoptic_send_wire.swift). The handle that moves a send
        // is a view laid over this (@see SendTapDotView).
        // The wire of the send in the hand (its handle hovered or dragged), else of the send cards selected, is
        // brought FORWARD: solid and bright, the others faded.
        let forward: Set<UUID> = focusedSendWire.map { [$0] }
            ?? Set(d.sendCards.map(\.id).filter { actions.sendCardSelected?($0) ?? false })
        SendWire.draw(ctx, cards: d.sendCards, forward: forward)
    }
}

// MARK: - A '+' on the wire (§B.2): a click opens the browser, a drag asks for a gain, a branch or a send

/// The '+' itself: an OPAQUE disc laid over the wire. Its gesture is a `DragGesture(minimumDistance: 0)`
/// so that the click (< 6 pt, @see SynopticPlusGesture.isClick) and the drags are ONE gesture, whose
/// meaning is decided at the release by the layout. The view reports, it decides nothing.
private struct SynopticPlusButton: View {
    /// A drag is in flight from this '+'.
    let active: Bool
    let onChanged: (CGSize) -> Void
    let onEnded: (CGSize) -> Void

    var body: some View {
        let tint = active ? Color.accentColor : Color.secondary
        Image(systemName: "plus")
            .font(.system(size: 10, weight: active ? .bold : .regular))
            .foregroundStyle(tint)
            .frame(width: SynopticLayout.plusW, height: SynopticLayout.plusW)
            .background(Circle().fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(Circle().strokeBorder(active ? tint : tint.opacity(0.6),
                                           style: StrokeStyle(lineWidth: 1, dash: active ? [] : [2, 2])))
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { onChanged($0.translation) }
                .onEnded { onEnded($0.translation) })
    }
}

/// What a drag out of a '+' would make if the hand let go here: a dashed line from the '+' to the pointer,
/// and beside the pointer a ghost card naming the result — or "not here" (§B.2). Pure display.
private struct SynopticPlusGhostView: View {
    let from: CGPoint
    let translation: CGSize
    let ghost: SynopticPlusGhost

    private static let labelH: CGFloat = SynopticLayout.cardH - 6

    // The category's NAME is read from the store inside the body: tracked, so a rename shows on the ghost.
    var body: some View { WithPerceptionTracking { perceivedBody } }

    @ViewBuilder private var perceivedBody: some View {
        let to = CGPoint(x: from.x + translation.width, y: from.y + translation.height)
        let valid = isValid
        let tint = valid ? Color.accentColor : Color.secondary
        ZStack(alignment: .topLeading) {
            if ghost != .none {
                Path { p in p.move(to: from); p.addLine(to: to) }
                    .stroke(tint.opacity(0.7), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [3, 3]))
                label(tint: tint, valid: valid)
                    .fixedSize()
                    // Left-aligned on the pointer, a little to its right: the hand never covers it. An
                    // OFFSET (the label's height is fixed), which does not move the stack's own bounds.
                    .offset(x: to.x + 10, y: to.y - Self.labelH / 2)
            }
        }
    }

    /// False when letting go would do nothing: "not here", or a plugin no longer installed.
    private var isValid: Bool {
        switch ghost {
        case .notHere, .pluginMissing: return false
        default:                       return true
        }
    }

    @ViewBuilder
    private func label(tint: Color, valid: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(iconColor ?? (valid ? Color.primary : Color.secondary))
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(valid ? Color.primary : Color.secondary)
        .padding(.horizontal, 8)
        .frame(height: Self.labelH)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor).opacity(0.92)))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .strokeBorder(tint.opacity(valid ? 0.9 : 0.5), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
    }

    /// The zone's icon (@see SynopticPlusPresentation.symbol), "not here" and a missing plugin aside.
    private var symbol: String {
        switch ghost {
        case .gain, .none:             return SynopticPlusPresentation.symbol(for: .gain)
        case .gainPanMute:             return SynopticPlusPresentation.symbol(for: .gainPanMute)
        case .branch:                  return SynopticPlusPresentation.symbol(for: .branch)
        case .send:                    return SynopticPlusPresentation.symbol(for: .send)
        case .plugin:                  return PlusShortcutText.pluginSymbol
        case .category:                return SynopticPlusPresentation.symbol(for: .category(0))
        case .pluginMissing, .notHere: return "nosign"
        }
    }

    /// A category's dot takes its colour.
    private var iconColor: Color? {
        if case .category(let i) = ghost { return ObjekatPalette.pluginCategory(i) }
        return nil
    }

    private var text: String {
        switch ghost {
        case .gain, .none:             return L("synoptic.plus.ghost.gain")
        case .gainPanMute:             return L("synoptic.plus.ghost.gainPanMute")
        case .branch:                  return L("synoptic.plus.ghost.branch")
        case .send:                    return L("synoptic.plus.ghost.send")
        case .plugin(let name):        return name
        // A colour category goes by the NAME the hand gave it ("● Name", the dot in the category's colour).
        case .category(let i):         return PlusShortcutText.categoryLabel(PluginCategoryStore.shared.categoryName(i))
        case .pluginMissing(let name): return L("synoptic.plus.ghost.pluginMissing", name)
        case .notHere:                 return L("synoptic.plus.ghost.notHere")
        }
    }
}

// MARK: - The '+' hover (§B.3): one AppKit tracking area over the whole canvas

/// Reports the pointer's position over the canvas (nil when it leaves), in the canvas's own coordinates,
/// WITHOUT taking a click (`hitTest` → nil). A SwiftUI `.onContinuousHover` on the canvas would go
/// `.ended` as soon as the pointer enters a child view (a card, a zone), which is where the lines of the
/// '+' run between — hence AppKit, as the timeline does (@see HoverTracker).
private struct SynopticHoverTracker: NSViewRepresentable {
    var onHover: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackerView {
        let v = TrackerView()
        v.onHover = onHover
        return v
    }

    func updateNSView(_ nsView: TrackerView, context: Context) {
        nsView.onHover = onHover
    }

    final class TrackerView: NSView {
        var onHover: ((CGPoint?) -> Void)?
        private var trackingArea: NSTrackingArea?

        override var isFlipped: Bool { true }   // SwiftUI's coordinates (origin top-left)
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard trackingArea == nil else { return }
            let t = NSTrackingArea(rect: bounds,
                                   options: [.activeInActiveApp, .mouseMoved, .mouseEnteredAndExited,
                                             .inVisibleRect],
                                   owner: self, userInfo: nil)
            addTrackingArea(t)
            trackingArea = t
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.acceptsMouseMovedEvents = true
        }

        override func mouseMoved(with event: NSEvent) { onHover?(convert(event.locationInWindow, from: nil)) }
        override func mouseEntered(with event: NSEvent) { onHover?(convert(event.locationInWindow, from: nil)) }
        override func mouseExited(with event: NSEvent) { onHover?(nil) }
    }
}
