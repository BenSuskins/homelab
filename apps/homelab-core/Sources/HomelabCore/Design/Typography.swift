import SwiftUI

/// Semantic styles preserve the system text size on every surface.
public enum Typeface {
    public static let screenTitle = Font.largeTitle.weight(.bold)
    public static let title = Font.title2.weight(.semibold)
    public static let headline = Font.headline
    public static let metric = Font.title2.weight(.bold).monospacedDigit()
    public static let body = Font.body
    public static let caption = Font.subheadline
    public static let footnote = Font.footnote
    /// A label laid over artwork.
    public static let badge = Font.caption2.bold()
    public static let badgeSymbol = Font.caption.bold()
    public static let sectionLabel = Font.title3.weight(.semibold)
    public static let mono = Font.callout.monospaced()
    public static let monoSmall = Font.footnote.monospaced()
}

/// The four sizes a widget uses. The smallest is 11 points at the default size.
public enum WidgetTypeface {
    public static let metric = Font.title.weight(.semibold).monospacedDigit()
    public static let title = Font.headline
    public static let body = Font.footnote
    public static let detail = Font.caption2
}

/// The spacing steps are 2, 4, 8, 12, 16, 20, 24 and 32. Use a name below where
/// one fits. `apps/homelab-ios/check-design.sh` rejects other steps in the iOS app.
public enum Metrics {
    /// The margin at each side of a screen.
    public static let gutter: CGFloat = 20
    /// The room below the last item on a screen.
    public static let screenBottom: CGFloat = 32
    public static let sectionSpacing: CGFloat = 24
    /// Between cards, and between a section title and its content.
    public static let cardSpacing: CGFloat = 12
    public static let cardPadding: CGFloat = 16
    /// Between the parts of a row, such as an icon and its text.
    public static let rowSpacing: CGFloat = 12
    /// Above and below the content of a row.
    public static let rowPadding: CGFloat = 12

    public static let corner: CGFloat = 22
    public static let innerCorner: CGFloat = 12
    public static let hairline: CGFloat = 1

    public static let iconBadge: CGFloat = 32
    public static let touchTarget: CGFloat = 44
    /// Fields, menus and the main action on a screen.
    public static let controlHeight: CGFloat = 48

    /// Where the text starts in a card row that leads with something this wide.
    public static func textInset(after leading: CGFloat) -> CGFloat {
        cardPadding + leading + rowSpacing
    }
}
