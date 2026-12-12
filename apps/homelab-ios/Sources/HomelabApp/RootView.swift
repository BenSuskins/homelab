import HomelabCore
import Observation
import SwiftUI

enum AppTab: Hashable {
    case home, deployments, health, media
}

enum HealthDestination: Hashable {
    case host(String)
    case logs(String?)
}

enum MediaDiscoveryFeed: Hashable {
    case popular(SeerrMediaType)
    case trending(SeerrMediaType)
    case upcoming(SeerrMediaType)
    case genre(SeerrMediaType, SeerrGenre)

    var title: String {
        switch self {
        case .popular(.movie): "Popular movies"
        case .popular(.tv): "Popular TV shows"
        case .trending(.movie): "Trending movies"
        case .trending(.tv): "Trending TV shows"
        case .upcoming(.movie): "Upcoming movies"
        case .upcoming(.tv): "Upcoming TV shows"
        case .genre(let type, let genre): "\(genre.name) \(type == .movie ? "movies" : "TV shows")"
        default: "Discover media"
        }
    }
}

enum MediaDestination: Hashable {
    case requests
    case discovery(MediaDiscoveryFeed)
    case arrivals
    case genres(SeerrMediaType)
}

@Observable @MainActor
final class AppNavigation {
    var selectedTab: AppTab = .home
    var healthPath: [HealthDestination] = []
    var mediaPath: [MediaDestination] = []

    func openHealth(_ destination: HealthDestination? = nil) {
        healthPath = destination.map { [$0] } ?? []
        selectedTab = .health
    }

    func openMediaRequests() {
        mediaPath = [.requests]
        selectedTab = .media
    }

    func openDeployments() {
        selectedTab = .deployments
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    static let preferenceKey = "homelab.appearance"

    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct RootView: View {
    @Environment(Session.self) private var session
    @Environment(\.colorScheme) private var colorScheme
    @State private var navigation = AppNavigation()

    var body: some View {
        content
            .environment(navigation)
            // One line wires the whole palette: every view below reads
            // `\.palette` and none of them knows which appearance it is in.
            .homelabPalette(colorScheme)
            .tint(Palette.forScheme(colorScheme).accent)
            .onOpenURL { url in
                guard url.scheme == "homelab" else { return }
                switch url.host {
                case "home": navigation.selectedTab = .home
                case "pull-requests", "deployments": navigation.openDeployments()
                case "health": navigation.openHealth()
                case "logs": navigation.openHealth(.logs(nil))
                case "media": navigation.selectedTab = .media
                default: break
                }
            }

    }

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .checking:
            LoadingScreen()
        case .signedOut(let message):
            SignInView(message: message)
        case .awaitingAuthorisation(let grant):
            DeviceCodeView(grant: grant)
        case .signedIn:
            if let state = session.appState {
                SignedInView(state: state, isDemo: session.isDemo)
            } else {
                LoadingScreen()
            }
        }
    }
}

private struct LoadingScreen: View {
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            palette.canvas.ignoresSafeArea()
            ProgressView().tint(palette.textSecondary)
        }
    }
}

private struct SignedInView: View {
    let state: AppState

    @State private var media: MediaStore

    init(state: AppState, isDemo: Bool) {
        self.state = state
        _media = State(initialValue: MediaStore(isDemo: isDemo))
    }
    @Environment(Session.self) private var session
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var navigation = navigation

        TabView(selection: $navigation.selectedTab) {
            Tab("Home", systemImage: "square.grid.2x2", value: .home) {
                NavigationStack { HomeView() }
            }
            Tab("Deployments", systemImage: "arrow.triangle.2.circlepath", value: .deployments) {
                NavigationStack { DeploymentsView() }
            }
            Tab("Health", systemImage: "waveform.path.ecg", value: .health) {
                NavigationStack(path: $navigation.healthPath) {
                    HealthView()
                        .navigationDestination(for: HealthDestination.self) { destination in
                            switch destination {
                            case .host(let host):
                                HostDetailView(hostName: host)
                            case .logs(let host):
                                LogsView(hostFilter: host)
                            }
                        }
                }
            }
            Tab("Media", systemImage: "play.rectangle.on.rectangle", value: .media) {
                NavigationStack(path: $navigation.mediaPath) {
                    MediaView()
                        .navigationDestination(for: MediaDestination.self) { destination in
                            switch destination {
                            case .requests: MediaRequestsView()
                            case .discovery(let feed): MediaDiscoveryView(feed: feed)
                            case .arrivals: MediaArrivalsView()
                            case .genres(let type): MediaGenresView(type: type)
                            }
                        }
                }
            }
        }
        .toolbarBackground(
            reduceTransparency ? AnyShapeStyle(palette.surfaceRaised) : AnyShapeStyle(.ultraThinMaterial),
            for: .tabBar
        )
        .toolbarBackground(.visible, for: .tabBar)
        .environment(state)
        .environment(media)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            state.start()
            // Keychain restoration must not wait for GitHub, Prometheus or Loki.
            async let refresh: Void = session.refresh()
            await media.restore()
            await refresh
        }
        // A grant revoked on github.com shows up as a 401 on the next poll;
        // drop to sign-in rather than sitting behind a permanent error.
        .onChange(of: state.lastFailure) { _, failure in
            Task { await session.handleIfUnauthenticated(failure) }
        }
    }
}
