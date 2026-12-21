import HomelabCore
import SwiftUI

// Shared layout and controls for the Homelab command centre.

struct ScreenHeader: View {
    let title: String
    var backTitle: String? = nil
    var onBack: (() -> Void)? = nil
    var profileAction: (() -> Void)? = nil

    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                if let backTitle, let onBack {
                    Button(action: onBack) {
                        Label(backTitle, systemImage: "chevron.left")
                            .font(Typeface.footnote.weight(.medium))
                            .foregroundStyle(palette.textSecondary)
                            .frame(minHeight: 28, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }

                Text(title)
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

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
    @Environment(\.palette) private var palette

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
            .background(
                RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                    .fill(palette.surface)
            )
    }
}

struct DashboardTile: View {
    @Environment(\.palette) private var palette

    let title: String
    let value: String
    let symbol: String
    let tint: Color
    var detail: String? = nil
    var trend: [MetricPoint]? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 6) {
                DashboardIcon(symbol: symbol, tint: tint)
                Spacer(minLength: 0)
                Text(value)
                    .font(.title2.weight(.bold).monospacedDigit())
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
                if trend.count > 1 {
                    Sparkline(points: trend, tint: tint, height: 30)
                        .accessibilityLabel("\(title) trend")
                } else {
                    Text("No history for this range")
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.textSecondary)
                        .frame(minHeight: 30, alignment: .topLeading)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: detail == nil ? 112 : 124, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: Metrics.corner)
                .fill(palette.surface)
                .overlay {
                    RoundedRectangle(cornerRadius: Metrics.corner)
                        .fill(tint.opacity(0.10))
                }
        }
        .accessibilityElement(children: .combine)
    }
}

struct DashboardIcon: View {
    let symbol: String
    let tint: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 32, height: 32)
            .background(tint.opacity(0.14), in: Circle())
            .accessibilityHidden(true)
    }
}

struct DashboardLinkLabel: View {
    @Environment(\.palette) private var palette

    let title: String
    let detail: String
    let symbol: String

    var body: some View {
        Card(padding: 16) {
            HStack(spacing: 12) {
                DashboardIcon(symbol: symbol, tint: palette.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(Typeface.headline)
                        .foregroundStyle(palette.textPrimary)
                    Text(detail)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(Typeface.footnote.weight(.semibold))
                    .foregroundStyle(palette.textTertiary)
                    .accessibilityHidden(true)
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
        .padding(.horizontal, 2)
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
            .background(palette.canvas.ignoresSafeArea())
    }
}

extension View {
    func screenBackground() -> some View { modifier(ScreenBackground()) }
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
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule().fill((tint ?? palette.textSecondary).opacity(0.12))
        )
    }
}

struct TrendBadge: View {
    @Environment(\.palette) private var palette

    let change: Double?
    var risingIsBad: Bool = true
    var threshold: Double = 0.1

    var body: some View {
        if let change, abs(change) >= threshold, abs(change) <= 2 {
            let rising = change > 0
            let bad = rising == risingIsBad
            HStack(spacing: 2) {
                Image(systemName: rising ? "arrow.up.right" : "arrow.down.right")
                    .font(Typeface.footnote.weight(.bold))
                Text("\(Int((abs(change) * 100).rounded()))%")
                    .font(Typeface.footnote)
            }
            .foregroundStyle(bad ? palette.warning : palette.textTertiary)
        }
    }
}

// MARK: Tiles

struct StatTile: View {
    @Environment(\.palette) private var palette

    let label: String
    let value: String
    var tint: Color?
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(value)
                .font(Typeface.metric(20))
                .foregroundStyle(tint ?? palette.textPrimary)
            Text(label)
                .font(Typeface.sectionLabel)
                .foregroundStyle(palette.textTertiary)
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StatStrip<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(spacing: 12))
        layout { content }
            .padding(.vertical, 12)
    }
}

// MARK: Controls

struct SegmentedControl<Value: Hashable & Identifiable>: View {
    @Environment(\.palette) private var palette

    let values: [Value]
    let title: (Value) -> String
    let selection: Value
    let onSelect: (Value) -> Void

    var body: some View {
        Picker("Time range", selection: Binding(get: { selection }, set: onSelect)) {
            ForEach(values) { value in
                Text(title(value)).tag(value)
            }
        }
        .pickerStyle(.segmented)
        .frame(minHeight: 44)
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
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(isEnabled ? (tint ?? palette.textPrimary) : palette.textTertiary)
                .frame(width: 44, height: 44)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.surfaceRaised)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: Metrics.hairline)
                )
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
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(tint ?? palette.textTertiary)
            Text(title)
                .font(Typeface.body)
                .foregroundStyle(palette.textPrimary)
            Text(message)
                .font(Typeface.caption)
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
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
        VStack(alignment: .leading, spacing: 1) {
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
    let retry: () async -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "wifi.slash")
                    .font(Typeface.body.weight(.semibold))
                    .foregroundStyle(palette.warning)
                    .frame(width: 24, height: 28)
                VStack(alignment: .leading, spacing: 5) {
                    Text(message)
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("Check your connection and try again.")
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.textSecondary)
                    Button("Retry") { Task { await retry() } }
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                        .frame(minHeight: 40, alignment: .leading)
                }
                Spacer(minLength: 0)
            }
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

extension AddonComponent {
    func tint(_ palette: Palette) -> Color {
        switch tone {
        case "accent": palette.accent
        case "positive": palette.positive
        case "negative": palette.negative
        case "warning": palette.warning
        case "progress": palette.inProgress
        default: palette.textSecondary
        }
    }
}

struct ComponentPill: View {
    @Environment(\.palette) private var palette
    let component: AddonComponent

    var body: some View {
        Pill(text: component.label, tint: component.tint(palette))
    }
}
