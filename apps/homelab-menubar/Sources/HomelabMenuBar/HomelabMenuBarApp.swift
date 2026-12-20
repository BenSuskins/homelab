import HomelabCore
import HomelabMenuBarCore
import SwiftUI

@main
struct HomelabMenuBarApp: App {
    /// One sign-in path with iOS. `gh` used to be this app's whole credential
    /// story; it now holds an OAuth token like
    /// the phone does, which is what removed the two-transport split — and the
    /// `PATH`-hunting that a GUI app needed to find `gh` at all.
    @State private var session = Session(
        configuration: .macOS,
        tokens: KeychainTokenStore(service: HomelabConfiguration.macOS.keychainService),
        cache: SnapshotCache(),
        notifier: FailureNotifier(),
        loginItem: LoginItemService(),
        healthMonitor: HealthMonitor(provider: DesktopHealth())
    )

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environment(session)
        } label: {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let glyph = glyphName(at: context.date)
                Image(systemName: glyph)
                    .symbolRenderingMode(glyph == GlyphState.failed.symbolName ? .multicolor : .monochrome)
            }
            .task { await session.restore() }
            .task(id: session.isSignedIn) { session.appState?.start() }
        }
        .menuBarExtraStyle(.window)

        WindowGroup("Pull request", for: PullRequestSummary.self) { $pullRequest in
            if let pullRequest, let state = session.appState {
                PullRequestDescriptionView(pullRequest: pullRequest)
                    .environment(state)
                    .frame(minWidth: 420, minHeight: 400)
            } else {
                ContentUnavailableView("Sign in to read pull requests", systemImage: "person.crop.circle")
            }
        }
        .defaultSize(width: 640, height: 720)

        Settings {
            SettingsView()
                .environment(session)
        }
    }

    /// Signed out, the glyph is the app's own state rather than the lab's —
    /// there is nothing to report until there is a token.
    private func glyphName(at date: Date) -> String {
        guard let state = session.appState else { return "server.rack" }
        switch state.snapshot.freshness(at: date) {
        case .unknown: return "questionmark.circle"
        case .stale: return "clock.badge.exclamationmark"
        case .current: return state.snapshot.glyph.symbolName
        }
    }
}
