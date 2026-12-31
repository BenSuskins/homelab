import HomelabCore
import SwiftUI

/// Rows that share one card, with a line between each two. Give it at least one row.
struct RowCard<Rows: View>: View {
    var dividerInset = Metrics.cardPadding
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                Group(subviews: rows()) { subviews in
                    ForEach(subviews) { row in
                        row
                        if row.id != subviews.last?.id { RowDivider(leading: dividerInset) }
                    }
                }
            }
        }
    }
}

extension View {
    /// Pads one row of a `RowCard` and lets all of it take a tap.
    func cardRow() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.cardPadding)
            .padding(.vertical, Metrics.rowPadding)
            .frame(minHeight: Metrics.touchTarget)
            .contentShape(Rectangle())
    }
}

/// A row with its value at the end. The value goes below when both don't fit on one line.
struct ValueRow: View {
    @Environment(\.palette) private var palette

    let title: String
    var icon: String? = nil
    var iconTone = ""
    var value: String? = nil
    /// Drawn instead of the value, which VoiceOver still reads.
    var valueSymbol: String? = nil
    var valueTone = ""
    var accessory: RowAccessory.Destination? = .screen

    var body: some View {
        HStack(spacing: Metrics.rowSpacing) {
            if let icon { DashboardIcon(symbol: icon, tint: palette.color(forTone: iconTone)) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Metrics.rowSpacing) {
                    name.lineLimit(1)
                    Spacer(minLength: 0)
                    reading.lineLimit(1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    name
                    reading
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let accessory { RowAccessory(destination: accessory) }
        }
        .cardRow()
        .accessibilityElement(children: .combine)
    }

    private var name: some View {
        Text(title).font(Typeface.body).foregroundStyle(palette.textPrimary)
    }

    @ViewBuilder private var reading: some View {
        if let value { RowValue(text: value, symbol: valueSymbol, tone: valueTone) }
    }
}

struct RowValue: View {
    @Environment(\.palette) private var palette
    let text: String
    var symbol: String? = nil
    var tone = ""

    var body: some View {
        Group {
            if let symbol {
                Image(systemName: symbol).fontWeight(.semibold).accessibilityLabel(text)
            } else {
                Text(text)
            }
        }
        .font(Typeface.caption)
        .foregroundStyle(palette.color(forTone: tone))
    }
}

extension RowValue {
    init(_ state: CopyState) { self.init(text: state.label, symbol: state.symbol, tone: state.tone ?? "") }
}

/// A few lines of a longer text, with a button for the rest.
struct ExpandableText: View {
    @Environment(\.palette) private var palette
    @State private var isExpanded = false
    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(text)
                .lineLimit(isExpanded ? nil : 3)
                .accessibilityLabel(text)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                .background {
                    Text(text)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
                .foregroundStyle(palette.textSecondary)
            if isExpanded || fullHeight > shownHeight + 1 {
                Button(isExpanded ? "Less" : "More") { isExpanded.toggle() }
                    .font(Typeface.caption.weight(.semibold))
                    .frame(minWidth: Metrics.touchTarget, minHeight: Metrics.touchTarget, alignment: .leading)
                    .contentShape(Rectangle())
                    .accessibilityHidden(true)
            }
        }
        .font(Typeface.body)
    }
}
