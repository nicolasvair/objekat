import SwiftUI

// MARK: - A colour category's chip (plugin browser: tab, "+" palette, "+" zone)

/// A plugin colour category as a STRIP, dressed exactly as a stem's (@see StripStyle, `stripChrome`): a dot of the
/// category's colour and, when the hand has named it, its name (11 pt medium, like `StemStripButton`'s). The tab
/// bar, the "+" page's palette and its zones all draw the colour through this one view, so that a colour reads the
/// same everywhere — and the way a bus does.
///
/// Pure display: no gesture, no help; the caller adds them. `isOpen` is the strip's "open" look (a fuller fill, an
/// accent border): the tab bar passes the page on screen.
struct CategoryChip: View {

    /// Where the chip sits, which sets its type and its room.
    enum Size {
        /// A tab of the browser's bar.
        case tab
        /// A chip of the "+" page's palette, and the drag's ghost (the dot and the name side by side).
        case palette
        /// A zone of the "+" circle: the dot over the name.
        case zone

        var dotDiameter: CGFloat {
            switch self {
            case .tab, .palette: return 9
            case .zone:          return 11
            }
        }

        var nameFont: Font {
            switch self {
            case .tab:     return .system(size: 11, weight: .medium)
            case .palette: return .system(size: 10, weight: .medium)
            case .zone:    return .system(size: 9, weight: .medium)
            }
        }

        /// The longest a name runs before it is cut with an ellipsis (the tooltip says it whole).
        var defaultNameWidth: CGFloat {
            switch self {
            case .tab, .palette: return 140
            case .zone:          return 84
            }
        }
    }

    /// The category's index in the plugin palette (@see ObjekatPalette.pluginCategory).
    let index: Int
    /// The name the hand gave it; nil = none, the chip is the dot alone.
    var name: String? = nil
    var size: Size = .tab
    var isOpen: Bool = false
    /// Overrides the room the name has (a zone's depends on its arc).
    var nameWidth: CGFloat? = nil

    private var tint: Color { ObjekatPalette.pluginCategory(index) }

    private var dot: some View {
        Circle().fill(tint).frame(width: size.dotDiameter, height: size.dotDiameter)
    }

    @ViewBuilder
    private var nameText: some View {
        if let name, !name.isEmpty {
            Text(verbatim: name)
                .font(size.nameFont)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: nameWidth ?? size.defaultNameWidth)
        }
    }

    var body: some View {
        Group {
            if size == .zone {
                VStack(spacing: 2) { dot; nameText }
            } else {
                HStack(spacing: 5) { dot; nameText }
            }
        }
        .stripChrome(tint: tint, isOpen: isOpen)
    }
}
