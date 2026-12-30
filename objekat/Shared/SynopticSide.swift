import Foundation

// MARK: - The side of the synoptic an object was left on: Image or Sound
//
// An object that has both opens on SOUND; the one whose hand went to Image comes back on Image, object by
// object. Only that second choice is held and written (`ProjectDocument.imageSynoptics`): the default costs
// nothing, and a project where nobody touched the switch carries no key. An interface state like the left
// panel's width and tab: outside the undo, and changing it never marks the project modified.
//
// Foundation only: tools/test_synoptic_side.swift compiles it alone.

enum SynopticSide {
    /// Which side is on screen. An object that has only a picture has no switch: Image, whatever is held.
    static func showsImage(pictureOnly: Bool, chosen: Bool) -> Bool { pictureOnly || chosen }

    /// What the file carries: the objects of `existing` left on Image, in an order that does not change between
    /// two saves. nil ⇒ nothing to write.
    static func persisted(_ chosen: Set<UUID>, existing: Set<UUID>) -> [UUID]? {
        let kept = chosen.intersection(existing).sorted { $0.uuidString < $1.uuidString }
        return kept.isEmpty ? nil : kept
    }

    /// What a file says, read TOLERANTLY: an entry that is no id is dropped, it never costs the project.
    static func resolved(saved: [String]?) -> Set<UUID> { Set((saved ?? []).compactMap(UUID.init(uuidString:))) }
}
