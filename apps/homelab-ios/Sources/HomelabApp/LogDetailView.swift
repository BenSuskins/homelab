import HomelabCore
import SwiftUI
import UIKit

/// One log line, opened: every field, every label and the raw line underneath, in case
/// the server read it wrongly. It is all in the row already, so it opens at once.
struct LogDetailView: View {
    let row: LogPage.Row
    /// Narrows the list behind the sheet to where this line came from.
    let onIsolate: (LogPage.Detail.Isolate) -> Void

    @Environment(\.palette) private var palette

    @State private var isShowingRaw = false
    @State private var copied: String?

    private var detail: LogPage.Detail { row.detail }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                    heading
                    message
                    tables
                    raw
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.top, 8)
                .padding(.bottom, Metrics.screenBottom)
            }
            .scrollIndicators(.hidden)
            .navigationTitle("Log line")
            .navigationBarTitleDisplayMode(.inline)
            .screenBackground()
            .sheetCloseButton()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Copy message") { copy(row.message, as: "message") }
                        Button("Copy raw line") { copy(detail.raw, as: "raw line") }
                        if let isolate = detail.isolate {
                            Divider()
                            Button(isolate.label) { onIsolate(isolate) }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(palette.textSecondary)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if let copied {
                    Text("Copied the \(copied)")
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(palette.surfaceRaised))
                        .overlay(Capsule().strokeBorder(palette.border, lineWidth: Metrics.hairline))
                        .padding(.bottom, 24)
                        .transition(.opacity)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: Status

    private var heading: some View {
        Card {
            VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                HStack(spacing: 8) {
                    Pill(text: row.level.label, tint: palette.color(forTone: row.level.tone))
                    // A guessed level is fine for a tint, but not as a fact on this screen.
                    Text(detail.note)
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.textTertiary)
                    Spacer(minLength: 0)
                    Pill(text: detail.shape)
                }

                if let title = detail.title, let isolate = detail.isolate {
                    Button { onIsolate(isolate) } label: {
                        HStack(spacing: 4) {
                            Text(title)
                                .font(Typeface.headline)
                                .foregroundStyle(palette.textPrimary)
                            Image(systemName: "line.3.horizontal.decrease.circle")
                                .font(Typeface.footnote)
                                .foregroundStyle(palette.accent)
                            Spacer(minLength: 0)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isolate.label)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) { readings }
                    VStack(alignment: .leading, spacing: 8) { readings }
                }

                Text(LogTime.stamp(row.writtenAt))
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textTertiary)
            }
        }
    }

    private var readings: some View {
        ForEach(detail.readings) { reading in
            Reading(label: reading.label, value: reading.value ?? reading.date.map(LogTime.clock))
        }
    }

    // MARK: Body

    private var message: some View {
        section {
            SectionHeader("Message")
        } content: {
            Text(row.message)
                .font(Typeface.mono)
                .foregroundStyle(palette.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var tables: some View {
        ForEach(detail.tables) { table in
            section {
                SectionHeader(table.heading) {
                    if let count = table.count {
                        Text(count)
                            .font(Typeface.footnote)
                            .foregroundStyle(palette.textTertiary)
                    }
                }
            } content: {
                KeyValueTable(pairs: table.rows)
            }
        }
    }

    /// Collapsed, because the whole point of the screen above it is that you
    /// should not have to read this. Open when the parse looks wrong.
    private var raw: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { isShowingRaw.toggle() }
            } label: {
                SectionHeader("Raw line") {
                    Image(systemName: isShowingRaw ? "chevron.up" : "chevron.down")
                        .font(Typeface.footnote.weight(.semibold))
                        .foregroundStyle(palette.textTertiary)
                }
                .frame(minHeight: Metrics.touchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isShowingRaw ? "Shown" : "Hidden")

            if isShowingRaw {
                Card {
                    Text(detail.raw)
                        .font(Typeface.monoSmall)
                        .foregroundStyle(palette.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func section<Header: View, Content: View>(
        @ViewBuilder header: () -> Header,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            header()
            Card(content: content)
        }
    }

    private func copy(_ value: String, as name: String) {
        UIPasteboard.general.string = value
        withAnimation { copied = name }
        Task {
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation { copied = nil }
        }
    }
}

/// Keys down the left, values down the right, values selectable and wrapping.
/// A `Grid` rather than an `HStack` per row so the keys line up, which is the
/// only reason a table beats a list of chips here.
private struct KeyValueTable: View {
    let pairs: [LogPage.Detail.Table.Row]

    @Environment(\.palette) private var palette

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 8) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                GridRow {
                    Text(pair.key)
                        .font(Typeface.monoSmall.weight(.semibold))
                        .foregroundStyle(palette.textTertiary)
                        .gridColumnAlignment(.leading)

                    Text(pair.value.isEmpty ? "—" : pair.value)
                        .font(Typeface.monoSmall)
                        .foregroundStyle(
                            pair.value.isEmpty ? palette.textTertiary : palette.textPrimary
                        )
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
