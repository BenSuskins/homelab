import SwiftUI

/// The main action on a screen. Use one in a group.
public struct ProminentButtonStyle: ButtonStyle {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typeface.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(palette.onAccent)
            .tint(palette.onAccent)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: Metrics.controlHeight)
            .background(palette.accent, in: Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.5)
    }
}

/// An action beside the thing it changes, such as Run, Merge or Retry.
public struct CompactButtonStyle: ButtonStyle {
    @Environment(\.palette) private var palette
    @Environment(\.isEnabled) private var isEnabled

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typeface.footnote.weight(.semibold))
            .foregroundStyle(palette.accent)
            .padding(.horizontal, 12)
            .frame(minWidth: Metrics.touchTarget, minHeight: Metrics.touchTarget)
            .background(palette.accentMuted, in: Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.5)
    }
}

extension ButtonStyle where Self == ProminentButtonStyle {
    public static var homelabProminent: ProminentButtonStyle { ProminentButtonStyle() }
}

extension ButtonStyle where Self == CompactButtonStyle {
    public static var homelabCompact: CompactButtonStyle { CompactButtonStyle() }
}
