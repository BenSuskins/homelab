import HomelabCore
import SwiftUI

// Shared layout and controls for the Homelab command centre.

struct ScreenHeader: View {
    let title: String
    var profileAction: (() -> Void)? = nil

    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .font(Typeface.screenTitle)
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 0)

            if let profileAction {
                ProfileButton(action: profileAction)
            }
        }
        .frame(minHeight: 48, alignment: .center)
        .accessibilityElement(children: .contain)
    }
}

struct Card<Content: View>: View {
    private let padding: CGFloat
    private let content: Content

    init(padding: CGFloat = Metrics.cardPadding, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(CardSurface(wash: nil))
    }
}

/// The surface behind every card. Its colour separates it from the page, so it
/// takes an outline only when Increase Contrast asks for one.
private struct CardSurface: ViewModifier {
    let wash: Color?

    @Environment(\.palette) private var palette
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background {
                shape.fill(palette.surface)
                    .overlay { if let wash { shape.fill(wash.opacity(0.10)) } }
                    .overlay {
                        if contrast == .increased {
                            shape.strokeBorder(palette.borderStrong, lineWidth: Metrics.hairline)
                        }
                    }
            }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
    }
}

/// The line between two rows of a card. It starts where the row's text starts
/// and ends at the card's padding.
struct RowDivider: View {
    @Environment(\.palette) private var palette

    var leading = Metrics.cardPadding
    var trailing = Metrics.cardPadding

    var body: some View {
        Rectangle()
            .fill(palette.border)
            .frame(height: Metrics.hairline)
            .padding(.leading, leading)
            .padding(.trailing, trailing)
            .accessibilityHidden(true)
    }
}

/// What a row does when tapped: a chevron stays in the app, an arrow leaves it.
struct RowAccessory: View {
    enum Destination: String {
        case screen = "chevron.right"
        case external = "arrow.up.right"
    }

    @Environment(\.palette) private var palette
    var destination = Destination.screen

    var body: some View {
        Image(systemName: destination.rawValue)
            .font(Typeface.footnote.weight(.semibold))
            .foregroundStyle(palette.textTertiary)
            .accessibilityHidden(true)
    }
}

struct LoadingRow: View {
    private let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        ProgressView(title)
            .frame(maxWidth: .infinity, minHeight: Metrics.touchTarget)
    }
}

struct DashboardTile: View {
    @Environment(\.palette) private var palette

    let title: String
    let value: String
    let symbol: String
    let tint: Color
    /// Set when the reading needs attention. It replaces the tint and the symbol,
    /// because a tile's own colour can look much like a status colour.
    var alert: Color? = nil
    var detail: String? = nil
    var trend: ScreenTrend? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                DashboardIcon(symbol: alert == nil ? symbol : "exclamationmark.triangle.fill", tint: shownTint)
                Spacer(minLength: 0)
                Text(value)
                    .font(Typeface.metric)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            Text(title)
                .font(Typeface.headline)
                .foregroundStyle(palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(Typeface.caption)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let trend {
                if trend.line.count > 1 {
                    Sparkline(points: trend.line, tint: shownTint, height: 30)
                        .accessibilityLabel("\(title) trend")
                } else {
                    Text(trend.empty)
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.textSecondary)
                        .frame(minHeight: 30, alignment: .topLeading)
                }
            }
        }
        .padding(Metrics.cardPadding)
        .frame(maxWidth: .infinity, minHeight: detail == nil ? 112 : 124, alignment: .topLeading)
        .modifier(CardSurface(wash: shownTint))
        .accessibilityElement(children: .combine)
    }

    private var shownTint: Color { alert ?? tint }
}

/// What each dashboard tile is about, in the same colour on every screen.
extension Palette {
    var hosts: Color { accent }
    var services: Color { inProgress }
    var pullRequests: Color { .pink }
    var mediaRequests: Color { .orange }

}

extension DashboardTile {
    init(_ tile: ScreenTile, palette: Palette) {
        self.init(
            title: tile.title, value: tile.value, symbol: tile.symbol, tint: palette.color(forTone: tile.tone),
            alert: tile.alert.map(palette.color(forTone:)), trend: tile.trend
        )
    }
}

struct DashboardIcon: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: Metrics.iconBadge, height: Metrics.iconBadge)
            .background(tint.opacity(0.14), in: Circle())
            .accessibilityHidden(true)
    }
}

struct DashboardLinkLabel: View {
    @Environment(\.palette) private var palette

    let title: String
    var detail: String? = nil
    let symbol: String

    var body: some View {
        Card {
            HStack(spacing: Metrics.rowSpacing) {
                DashboardIcon(symbol: symbol, tint: palette.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(Typeface.headline)
                        .foregroundStyle(palette.textPrimary)
                    if let detail {
                        Text(detail)
                            .font(Typeface.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                RowAccessory()
            }
            .frame(minHeight: 44)
        }
    }
}

struct SectionHeader<Trailing: View>: View {
    @Environment(\.palette) private var palette

    private let title: String
    private let trailing: Trailing

    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(Typeface.sectionLabel)
                .foregroundStyle(palette.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            trailing
        }
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(_ title: String) {
        self.init(title) { EmptyView() }
    }
}

struct ScreenBackground: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            // A scroll view is only as wide as its content.
            .frame(maxWidth: .infinity)
            .background(palette.canvas.ignoresSafeArea())
    }
}

extension View {
    func screenBackground() -> some View { modifier(ScreenBackground()) }

    /// Lines a scrolling page up with its title.
    func screenMargins() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, Metrics.screenBottom)
    }

    /// Lets a horizontal strip scroll to the edges of the screen. Its first item
    /// still starts at the margin. Use it on a strip inside `screenMargins()`.
    func fullWidthStrip() -> some View {
        scrollIndicators(.hidden)
            .contentMargins(.horizontal, Metrics.gutter, for: .scrollContent)
            .padding(.horizontal, -Metrics.gutter)
    }

    /// Keeps a tab's title above its first page, in place of the navigation bar.
    func pinnedHeader<Header: View>(@ViewBuilder _ header: () -> Header) -> some View {
        modifier(PinnedHeader(header: header()))
    }

    /// Dresses a page that another page opened. The system draws the back button, because
    /// hiding the navigation bar also turns off the swipe from the edge that goes back.
    func pushedScreen(_ title: String, profileAction: (() -> Void)? = nil) -> some View {
        modifier(PushedScreen(title: title, profileAction: profileAction))
    }

    /// Closes a sheet. Swiping down does the same.
    func sheetCloseButton(isDisabled: Bool = false) -> some View {
        modifier(SheetCloseButton(isDisabled: isDisabled))
    }

    /// The edge that says "type here" or "choose here".
    func controlField() -> some View { modifier(ControlField()) }
}

private struct PinnedHeader<Header: View>: ViewModifier {
    let header: Header

    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .toolbar(.hidden, for: .navigationBar)
            .screenBackground()
            .safeAreaInset(edge: .top, spacing: 0) {
                header
                    .padding(.horizontal, Metrics.gutter)
                    .padding(.top, 2)
                    .padding(.bottom, 8)
                    .background(palette.canvas)
            }
    }
}

private struct PushedScreen: ViewModifier {
    let title: String
    let profileAction: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .contentMargins(.top, 8, for: .scrollContent)
            .screenBackground()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                if let profileAction {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Profile", systemImage: "person.crop.circle", action: profileAction)
                    }
                }
            }
    }
}

private struct SheetCloseButton: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let isDisabled: Bool

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .disabled(isDisabled)
            }
        }
    }
}

private struct ControlField: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: Metrics.controlHeight)
            .background(palette.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.borderStrong, lineWidth: Metrics.hairline))
            .contentShape(Capsule())
    }
}

// MARK: Indicators

struct StatusDot: View {
    let colour: Color
    var size: CGFloat = 8
    var isPulsing: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false

    var body: some View {
        Circle()
            .fill(colour)
            .frame(width: size, height: size)
            .overlay {
                if isPulsing && !reduceMotion {
                    Circle()
                        .stroke(colour, lineWidth: 1)
                        .scaleEffect(isExpanded ? 2.2 : 1)
                        .opacity(isExpanded ? 0 : 0.8)
                        .animation(
                            .easeOut(duration: 1.4).repeatForever(autoreverses: false),
                            value: isExpanded
                        )
                }
            }
            .onAppear { isExpanded = isPulsing && !reduceMotion }
            .accessibilityHidden(true)
    }
}

struct Pill: View {
    @Environment(\.palette) private var palette

    let text: String
    var tint: Color?
    var icon: String?

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon).font(Typeface.footnote.weight(.bold))
            }
            Text(text)
                .font(Typeface.footnote)
        }
        .foregroundStyle(tint ?? palette.textSecondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule().fill((tint ?? palette.textSecondary).opacity(0.12))
        )
    }
}

// MARK: Controls

/// A short row of time ranges, one of which is always chosen.
struct RangePicker<Value: Hashable & Identifiable>: View {
    @Environment(\.palette) private var palette

    let values: [Value]
    let selection: Value
    let label: (Value) -> String
    let accessibilityLabel: (Value) -> String
    let onSelect: (Value) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(values) { value in
                let isSelected = value == selection
                Button { onSelect(value) } label: {
                    Text(label(value))
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(isSelected ? palette.accent : palette.textSecondary)
                        .padding(.horizontal, 4)
                        .frame(minWidth: Metrics.touchTarget, minHeight: Metrics.touchTarget)
                        .background(isSelected ? palette.accentMuted : .clear, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel(value))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(palette.surface, in: Capsule())
    }
}

struct IconButton: View {
    @Environment(\.palette) private var palette

    let symbol: String
    var label: String
    var tint: Color?
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Typeface.footnote.weight(.bold))
                .foregroundStyle(isEnabled ? (tint ?? palette.textPrimary) : palette.textTertiary)
                .frame(width: Metrics.touchTarget, height: Metrics.touchTarget)
                .background(palette.surfaceRaised, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }
}

struct EmptyState: View {
    @Environment(\.palette) private var palette

    let title: String
    let message: String
    var symbol: String = "tray"
    var tint: Color?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.title2.weight(.light))
                .foregroundStyle(tint ?? palette.textTertiary)
            Text(title)
                .font(Typeface.headline)
                .foregroundStyle(palette.textPrimary)
            Text(message)
                .font(Typeface.caption)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 16)
    }
}

struct OffTailnetNotice: View {
    @Environment(\.palette) private var palette

    let detail: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "network.slash")
                .font(Typeface.footnote)
            Text(detail)
                .font(Typeface.caption)
            Spacer(minLength: 0)
        }
        .foregroundStyle(palette.textSecondary)
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, Metrics.rowPadding)
        .background(
            RoundedRectangle(cornerRadius: Metrics.innerCorner, style: .continuous)
                .fill(palette.surfaceRaised)
        )
    }
}

struct Reading: View {
    @Environment(\.palette) private var palette

    let label: String
    let value: String?
    var tint: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(Typeface.footnote)
                .tracking(0.5)
                .foregroundStyle(palette.textTertiary)
            // A metric that is not reporting says so, rather than showing a
            // zero that reads like a healthy measurement.
            Text(value ?? "No data")
                .font(Typeface.caption.monospacedDigit())
                .foregroundStyle(value == nil ? palette.textTertiary : (tint ?? palette.textPrimary))
        }
    }
}

struct RequestFailure: View {
    let message: String
    /// A failure shown inside a card, which already has a surface and padding.
    var isInsideCard = false
    let retry: () async -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        if isInsideCard { content } else { Card { content } }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: Metrics.rowSpacing) {
            DashboardIcon(symbol: "exclamationmark.triangle.fill", tint: palette.warning)
            VStack(alignment: .leading, spacing: 4) {
                Text(message)
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
                Text("Try again, or check your connection.")
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textSecondary)
                Button("Retry") { Task { await retry() } }
                    .buttonStyle(.homelabCompact)
                    .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
    }
}

struct BackendImage<Content: View, Placeholder: View>: View {
    let url: URL
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { content(Image(uiImage: image)) }
            else { placeholder() }
        }
        .task(id: url) {
            image = nil
            if let data = try? await Backend.imageData(url), !Task.isCancelled {
                image = UIImage(data: data)
            }
        }
    }
}

extension Palette {
    /// The colour for a tone named by the server.
    func color(forTone tone: String) -> Color {
        switch tone {
        case "accent": accent
        case "positive": positive
        case "negative": negative
        case "warning": warning
        case "progress": inProgress
        // Subjects keep one colour on every screen.
        case "hosts", "cpu": hosts
        case "services", "load": services
        case "memory": .pink
        case "disk": .orange
        default: textSecondary
        }
    }
}

extension AddonComponent {
    func tint(_ palette: Palette) -> Color { palette.color(forTone: tone) }
}

/// The server's questions waiting for an answer. A choice can lead to one more
/// question, which needs its own slot because SwiftUI clears the first on dismissal.
struct PendingConfirmation {
    var first: ScreenAction?
    var second: ScreenAction?

    var isActive: Bool { first != nil || second != nil }
}

extension View {
    /// Asks the server's questions, then passes on the action that was chosen.
    func confirms(_ pending: Binding<PendingConfirmation>, perform: @escaping (ScreenAction) -> Void) -> some View {
        modifier(ConfirmationModifier(pending: pending, perform: perform))
    }
}

private struct ConfirmationModifier: ViewModifier {
    @Binding var pending: PendingConfirmation
    let perform: (ScreenAction) -> Void

    func body(content: Content) -> some View {
        content
            .confirmationDialog(pending.first?.confirm?.title ?? "", isPresented: presented($pending.first),
                                titleVisibility: .visible, presenting: pending.first?.confirm) { confirm in
                choices(confirm)
            } message: { Text($0.message) }
            .alert(pending.second?.confirm?.title ?? "", isPresented: presented($pending.second),
                   presenting: pending.second?.confirm) { confirm in
                choices(confirm)
            } message: { Text($0.message) }
    }

    @ViewBuilder
    private func choices(_ confirm: ScreenAction.Confirmation) -> some View {
        ForEach(confirm.actions) { action in
            Button(action.label, role: action.isDestructive ? .destructive : nil) {
                if action.confirm == nil { perform(action) } else { pending.second = action }
            }
        }
        Button("Cancel", role: .cancel) {}
    }

    private func presented(_ question: Binding<ScreenAction?>) -> Binding<Bool> {
        Binding(get: { question.wrappedValue != nil }, set: { if !$0 { question.wrappedValue = nil } })
    }
}

struct ComponentPill: View {
    @Environment(\.palette) private var palette
    let component: AddonComponent

    var body: some View {
        Pill(text: component.label, tint: component.tint(palette))
    }
}

/// What to tell the person when a screen did not load.
func screenMessage(_ error: Error) -> String {
    (error as? ScreenFailure)?.message ?? "The Homelab server did not answer. Check your connection."
}
