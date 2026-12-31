import HomelabCore
import SwiftUI

// Stand-ins for content that has not arrived. They reuse the real cards, tiles and
// rows, so the page keeps its shape when the content replaces them.

extension View {
    /// Greys out sample content while the real content loads. VoiceOver reads only the label.
    func skeleton(_ label: String) -> some View { modifier(SkeletonStyle(label: label)) }
}

private struct SkeletonStyle: ViewModifier {
    let label: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        pulsing(content.redacted(reason: .placeholder))
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }

    @ViewBuilder
    private func pulsing(_ content: some View) -> some View {
        if reduceMotion {
            content
        } else {
            content.phaseAnimator([1, 0.55]) { view, opacity in
                view.opacity(opacity)
            } animation: { _ in .easeInOut(duration: 0.9) }
        }
    }
}

/// A plain shape for a control or a picture.
struct SkeletonBlock: View {
    @Environment(\.palette) private var palette
    var cornerRadius = Metrics.innerCorner

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(palette.surfaceRaised)
    }
}

/// Stands in for a compact button.
struct SkeletonButton: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Capsule().fill(palette.surfaceRaised).frame(width: 96, height: Metrics.touchTarget)
    }
}

// MARK: Tiles

struct SkeletonTile: View {
    @Environment(\.palette) private var palette
    var hasTrend = false

    var body: some View {
        DashboardTile(
            title: "Reading", value: "00", symbol: "circle", tint: palette.textTertiary,
            detail: "Some detail", reservesTrend: hasTrend
        )
    }
}

// MARK: Rows

/// A title over one line of detail, with an optional leading icon.
struct SkeletonLabel: View {
    @Environment(\.palette) private var palette
    var hasIcon = true
    var hasStatus = false

    var body: some View {
        HStack(spacing: Metrics.rowSpacing) {
            if hasIcon { DashboardIcon(symbol: "circle", tint: palette.textTertiary) }
            VStack(alignment: .leading, spacing: 4) {
                Text("A short title")
                    .font(Typeface.headline)
                    .foregroundStyle(palette.textPrimary)
                Text("One line of supporting detail")
                    .font(Typeface.caption)
                    .foregroundStyle(palette.textSecondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if hasStatus {
                Text("Status")
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .frame(minHeight: Metrics.touchTarget)
    }
}

/// Rows that share one card, like hosts, activity and log lines.
struct SkeletonRows: View {
    var count = 5
    var hasIcon = true

    var body: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                ForEach(0..<count, id: \.self) { index in
                    if index > 0 {
                        RowDivider(leading: hasIcon ? Metrics.textInset(after: Metrics.iconBadge) : Metrics.cardPadding)
                    }
                    SkeletonLabel(hasIcon: hasIcon, hasStatus: true)
                        .padding(.horizontal, Metrics.cardPadding)
                        .padding(.vertical, Metrics.rowPadding)
                }
            }
        }
    }
}

/// A row with its button below the text.
struct SkeletonActionRow: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SkeletonLabel(hasIcon: false)
            SkeletonButton()
        }
    }
}

struct SkeletonActionRows: View {
    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
            ForEach(0..<6, id: \.self) { _ in SkeletonActionRow() }
        }
    }
}

/// Lines of running text.
struct SkeletonParagraph: View {
    @Environment(\.palette) private var palette

    var body: some View {
        Text("Several lines of sample text that stand in for a description until the real one arrives from the server.")
            .font(Typeface.body)
            .foregroundStyle(palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Artwork

struct SkeletonPoster: View {
    @Environment(\.palette) private var palette
    var aspectRatio: CGFloat = 2.0 / 3
    var titleLines = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SkeletonBlock().aspectRatio(aspectRatio, contentMode: .fit)
            Text("A title")
                .font(Typeface.caption.weight(.semibold))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(titleLines, reservesSpace: true)
        }
    }
}

/// One row of artwork that runs off the edge of the screen.
struct SkeletonStrip: View {
    var poster = SkeletonPoster()
    var width: CGFloat = 112

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(0..<4, id: \.self) { _ in poster.frame(width: width) }
            }
        }
        .scrollDisabled(true)
        .fullWidthStrip()
    }
}

struct SkeletonGrid: View {
    @Environment(\.dynamicTypeSize) private var textSize
    var count = 9
    var poster = SkeletonPoster()

    var body: some View {
        LazyVGrid(columns: posterColumns(for: textSize), alignment: .leading, spacing: 20) {
            ForEach(0..<count, id: \.self) { _ in poster }
        }
    }
}
