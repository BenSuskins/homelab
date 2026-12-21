import HomelabCore
import SwiftUI

/// Everything that is about the app rather than about the homelab: which
/// account it is signed in as, what it is pointed at, and the way out.
///
/// Sign-out lives here because it used to sit two rows under the button that
/// deploys six hosts. A sheet behind an avatar is one deliberate tap further
/// away, which for the only irreversible control in the app is the right
/// distance.
struct ProfileView: View {
    @Environment(Session.self) private var session
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var isConfirmingSignOut = false
    @State private var isSigningOutOfSeerr = false
    @State private var seerrSignOutError: String?
    @AppStorage(AppAppearance.preferenceKey) private var appearanceRawValue = AppAppearance.system.rawValue

    private var state: AppState? { session.appState }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                    account
                    repository
                    appSettings
                    diagnostics
                    signOut
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
            .screenBackground()
            .navigationTitle("Profile")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(Typeface.caption)
                        .foregroundStyle(palette.accent)
                }
            }
        }
    }

    // MARK: Sections

    private var account: some View {
        Card(padding: 16) {
            HStack(spacing: 14) {
                avatar

                VStack(alignment: .leading, spacing: 5) {
                    Text(session.isDemo ? "Demo mode" : (session.viewer?.displayName ?? "Signed in"))
                        .font(.title2.weight(.bold))
                        .foregroundStyle(palette.textPrimary)
                    Text(session.isDemo ? "Sample data" : (session.viewer.map { "@\($0.login)" } ?? "GitHub device flow"))
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                }

                Spacer(minLength: 0)

                if let url = session.viewer?.profileURL {
                    IconButton(symbol: "arrow.up.right", label: "Open GitHub profile", tint: palette.textSecondary) {
                        openURL(url)
                    }
                }
            }
        }
    }

    private var avatar: some View {
        ZStack {
            Circle()
                .fill(palette.accentMuted)

            if let url = session.viewer?.avatarURL {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Text(session.viewer?.initial ?? "?")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                }
                .clipShape(Circle())
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .frame(width: 58, height: 58)
        .accessibilityHidden(true)
    }

    private var repository: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("Repository")
            Card(padding: 16) {
                VStack(spacing: 12) {
                    DetailRow(
                        label: "Name",
                        value: state?.repository.slug ?? RepositoryReference.homelab.slug
                    )
                    Divider().overlay(palette.border)
                    DetailRow(
                        label: "Branch",
                        value: state?.repository.defaultBranch ?? "main"
                    )
                    Divider().overlay(palette.border)
                    DetailRow(
                        label: "Last refresh",
                        value: state?.snapshot.lastRefreshedAt.map { RelativeTime.ago($0) } ?? "—"
                    )
                }
            }
        }
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                DashboardIcon(symbol: "circle.lefthalf.filled", tint: palette.accent)
                Text("Appearance")
                    .font(Typeface.headline)
                    .foregroundStyle(palette.textPrimary)
            }
            Picker("Appearance", selection: $appearanceRawValue) {
                ForEach(AppAppearance.allCases) { option in
                    Text(option.label).tag(option.rawValue)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("App appearance")

            Text("System follows your iPhone’s appearance.")
                .font(Typeface.footnote)
                .foregroundStyle(palette.textSecondary)
        }
    }

    private var appSettings: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("App settings")
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 14) {
                    appearance
                    Divider().overlay(palette.border)
                    Note(
                        symbol: "faceid",
                        title: "Writes are behind Face ID",
                        detail: "Run and Merge can deploy. Cancel stops a workflow. Reads are not gated."
                    )
                    Divider().overlay(palette.border).padding(.leading, 42)
                    Note(
                        symbol: "network",
                        title: "Health and logs need the tailnet",
                        detail: "Prometheus and Loki are reachable over Tailscale only. "
                            + "Runs and pull requests work from anywhere."
                    )
                    Divider().overlay(palette.border).padding(.leading, 42)
                    Note(
                        symbol: "clock.arrow.circlepath",
                        title: "Widgets refresh when iOS allows",
                        detail: "A widget is an ambient indicator, not an alert — "
                            + "the refresh interval is a hint the system may honour late."
                    )
                }
            }
        }
    }

    private var diagnostics: some View {
        NavigationLink {
            DiagnosticHistoryView()
        } label: {
            HStack {
                Label("Diagnostics", systemImage: "stethoscope")
                Spacer()
                Image(systemName: "chevron.right")
            }
            .foregroundStyle(palette.textPrimary)
            .padding(16)
        }
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private var signOut: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("Session")
            if media.isSignedIn && !session.isDemo {
                Button(role: .destructive) {
                    Task {
                        isSigningOutOfSeerr = true
                        seerrSignOutError = nil
                        await media.signOut()
                        if media.isSignedIn { seerrSignOutError = media.failure }
                        isSigningOutOfSeerr = false
                    }
                } label: {
                    signOutLabel("Sign out of Seerr", busy: isSigningOutOfSeerr)
                }
                .buttonStyle(.plain)
                .disabled(isSigningOutOfSeerr)
                if let seerrSignOutError {
                    Text(seerrSignOutError)
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.negative)
                }
            }
            Button {
                isConfirmingSignOut = true
            } label: {
                signOutLabel(session.isDemo ? "Exit demo" : "Sign out of GitHub")
            }
            .buttonStyle(.plain)
            .confirmationDialog(
                session.isDemo ? "Exit demo?" : "Sign out of GitHub?",
                isPresented: $isConfirmingSignOut,
                titleVisibility: .visible
            ) {
                Button(session.isDemo ? "Exit demo" : "Sign out", role: .destructive) {
                    Task {
                        await session.signOut()
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(session.isDemo ? "Sample changes will be discarded." : "The token is removed from the Keychain. The widgets keep showing their last reading until they next refresh.")
            }
        }
    }

    private func signOutLabel(_ title: String, busy: Bool = false) -> some View {
        Card(padding: 16) {
            HStack(spacing: 12) {
                DashboardIcon(symbol: "rectangle.portrait.and.arrow.right", tint: palette.negative)
                Text(title)
                    .font(Typeface.headline)
                    .foregroundStyle(palette.negative)
                Spacer(minLength: 0)
                if busy { ProgressView() }
            }
            .frame(minHeight: 44)
        }
    }

}

private struct DetailRow: View {
    @Environment(\.palette) private var palette

    let label: String
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(label).font(Typeface.caption.weight(.semibold)).foregroundStyle(palette.textPrimary)
                Spacer(minLength: 12)
                Text(value).font(Typeface.body.monospacedDigit()).foregroundStyle(palette.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(Typeface.caption.weight(.semibold)).foregroundStyle(palette.textPrimary)
                Text(value).font(Typeface.body.monospacedDigit()).foregroundStyle(palette.textSecondary)
                    .textSelection(.enabled)
            }
        }
    }
}

private struct Note: View {
    @Environment(\.palette) private var palette

    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            DashboardIcon(symbol: symbol, tint: palette.accent)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(Typeface.headline)
                    .foregroundStyle(palette.textPrimary)
                Text(detail)
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Diagnostics contain only the typed fields emitted by HomelabCore.
private struct DiagnosticHistoryView: View {
    @State private var events: [DiagnosticEvent] = []
    @State private var confirmClear = false

    private var export: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(events), let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    var body: some View {
        List {
            Section {
                Text("Diagnostics stay on this device until you share them. They do not include credentials, addresses or media titles.")
                    .font(.footnote)
                ShareLink("Share diagnostics", item: export)
                    .disabled(events.isEmpty)
                Button("Clear diagnostics", role: .destructive) { confirmClear = true }
                    .disabled(events.isEmpty)
            }
            Section("Recent events") {
                if events.isEmpty { Text("No diagnostic events") }
                ForEach(Array(events.reversed().enumerated()), id: \.offset) { entry in
                    let event = entry.element
                    VStack(alignment: .leading) {
                        Text("\(event.feature.rawValue) · \(event.operation.rawValue) · \(event.outcome.rawValue)")
                        HStack {
                            Text(event.timestamp, style: .date)
                            Text(event.timestamp, style: .time)
                            if let status = event.status { Text("HTTP \(status)") }
                            if let duration = event.durationMilliseconds { Text("\(duration) ms") }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .navigationTitle("Diagnostics")
        .onAppear { events = Diagnostics.shared.events() }
        .confirmationDialog("Clear diagnostic history?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) {
                Diagnostics.shared.clear()
                events = Diagnostics.shared.events()
            }
        }
    }
}
