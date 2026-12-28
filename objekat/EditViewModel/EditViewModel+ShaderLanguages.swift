import Foundation

// MARK: - A coded effect whose language is not there (docs/spec/modele/video.md, M-HYD-26 ; interface, I-HYD-15, -16)
//
// The card keeps everything and lets the picture through. The hand is told where that changes something: when the
// project opens, before a video export, before a consolidation, which writes the picture for good.

extension EditViewModel {

    /// The names of the languages missing in `objects`, at any depth. `ranges`: only where it shows, as
    /// `missingSoundNames` counts it.
    func absentLanguageNames(in objects: [SoundObject], ranges: [ClosedRange<Double>]? = nil) -> [String] {
        var ids: [String] = []
        func walk(_ list: [SoundObject], from lo: Double, to hi: Double, looped: Bool) {
            for o in list {
                var a = lo, b = hi
                if !o.isInfiniteBus, !looped {
                    a = max(a, o.startTime); b = min(b, o.startTime + o.duration)
                }
                if let ranges {
                    guard b > a, ranges.contains(where: { $0.upperBound > a && $0.lowerBound < b }) else { continue }
                }
                for id in VideoShader.absentLanguages(o.videoEffects) where !ids.contains(id) { ids.append(id) }
                if case .group(let children, _) = o.kind { walk(children, from: a, to: b, looped: looped || o.loopEnabled) }
            }
        }
        walk(objects, from: -.infinity, to: .infinity, looped: false)
        return ids.map(ShaderLanguage.name)
    }

    /// Effects of a file or of a consolidated picture will be missing: said before starting, and the hand decides.
    func confirmWithoutLanguages(_ names: [String]) -> Bool {
        guard !names.isEmpty else { return true }
        return confirm(L("video.fx.shader.absent.title", names.joined(separator: ", ")), L("video.fx.shader.absent.render"),
                       yes: L("video.fx.shader.absent.continue"), no: L("common.cancel"), api: "allow_missing")
    }

    func confirmVideoExportWithoutLanguages(_ settings: ExportSettings, in ranges: [ClosedRange<Double>]) -> Bool {
        !settings.format.isVideo || confirmWithoutLanguages(absentLanguageNames(in: items, ranges: ranges))
    }

    /// Once per project and per launch: coming back to a tab is a load too.
    func reportAbsentLanguages() {
        let names = absentLanguageNames(in: items)
        guard !names.isEmpty, Self.toldOfLanguages.insert(projectURL?.path ?? "").inserted else { return }
        DispatchQueue.main.async {
            self.notify(L("video.fx.shader.absent.title", names.joined(separator: ", ")), L("video.fx.shader.absent.open"))
        }
    }
    private static var toldOfLanguages: Set<String> = []
}
