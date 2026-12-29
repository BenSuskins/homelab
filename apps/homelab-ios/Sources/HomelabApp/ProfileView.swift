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
                    if session.backend != nil || session.isDemo { connection }
                    appSettings
                    signOut
                }
                .screenMargins()
                .padding(.top, 8)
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
        Card {
            HStack(spacing: Metrics.rowSpacing) {
                avatar

                VStack(alignment: .leading, spacing: 4) {
                    Text(session.isDemo ? "Demo mode" : (session.viewer?.displayName ?? "Signed in"))
                        .font(.title2.weight(.bold))
                        .foregroundStyle(palette.textPrimary)
                    Text(session.isDemo ? "Sample data" : (session.viewer.map { "@\($0.login)" } ?? "Authelia"))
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
                BackendImage(url: url) { image in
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
        .frame(width: 56, height: 56)
        .accessibilityHidden(true)
    }

    private var showsRepository: Bool {
        session.isDemo || session.backend?.manifest.github != nil
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("Connection")
            Card {
                VStack(spacing: Metrics.rowPadding) {
                    if let backend = session.backend {
                        DetailRow(label: "Server", value: backend.origin.absoluteString)
                        if showsRepository { RowDivider(leading: 0, trailing: 0) }
                    }
                    if showsRepository { repositoryRows }
                }
            }
            if let backend = session.backend, backend.manifest.isAdmin, backend.manifest.github != nil {
                NavigationLink { RecoveryView(backend: backend) } label: {
                    DashboardLinkLabel(
                        title: "GitHub Actions recovery",
                        detail: "Run a workflow when the server is down",
                        symbol: "arrow.triangle.2.circlepath"
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var repositoryRows: some View {
        DetailRow(label: "Repository", value: state?.repository.slug ?? RepositoryReference.homelab.slug)
        RowDivider(leading: 0, trailing: 0)
        DetailRow(label: "Branch", value: state?.repository.defaultBranch ?? "main")
        RowDivider(leading: 0, trailing: 0)
        DetailRow(
            label: "Last refresh",
            value: state?.snapshot.lastRefreshedAt.map { RelativeTime.ago($0) } ?? "—"
        )
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            HStack(spacing: Metrics.rowSpacing) {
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
            Card {
                VStack(alignment: .leading, spacing: Metrics.rowPadding) {
                    appearance
                    RowDivider(leading: 0, trailing: 0)
                    Note(
                        symbol: "faceid",
                        title: "Writes are behind Face ID",
                        detail: "Run and Merge can deploy. Cancel stops a workflow. Reads are not gated."
                    )
                    RowDivider(leading: Metrics.iconBadge + Metrics.rowSpacing, trailing: 0)
                    Note(
                        symbol: "network",
                        title: "Health and logs need the tailnet",
                        detail: "Prometheus and Loki are reachable over Tailscale only. "
                            + "Runs and pull requests work from anywhere."
                    )
                    RowDivider(leading: Metrics.iconBadge + Metrics.rowSpacing, trailing: 0)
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

    private var signOut: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("Session")
            if media.credentialWarning == .clearFailed {
                Text("The saved Plex credential could not be removed.")
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.negative)
                Button("Retry removing Plex credential") {
                    Task { await media.retryPlexTokenRemoval() }
                }
                .buttonStyle(.homelabCompact)
            }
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
                signOutLabel(session.isDemo ? "Exit demo" : "Sign out of Homelab")
            }
            .buttonStyle(.plain)
            .confirmationDialog(
                session.isDemo ? "Exit demo?" : "Sign out of Homelab?",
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
        Card {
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
        HStack(alignment: .top, spacing: Metrics.rowSpacing) {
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
