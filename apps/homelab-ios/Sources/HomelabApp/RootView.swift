import HomelabCore
import Observation
import SwiftUI

enum AppTab: Hashable {
    case home, deployments, health, media
    case addon(String)
}

enum HealthDestination: Hashable {
    case host(String)
    case logs(String?)
}

enum MediaDiscoveryFeed: Hashable {
    case row(MediaRow)
    case genre(SeerrMediaType, SeerrGenre)

    var title: String {
        switch self {
        case .row(let row): row.title
        case .genre(let type, let genre): "\(genre.name) \(type == .movie ? "movies" : "TV shows")"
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
        case .signedIn:
            if let state = session.appState {
                SignedInView(state: state, isDemo: session.isDemo, manifest: session.backend?.manifest)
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
    @State private var activity: ActivityMonitor
    @State private var showingRecovery = false

    private var recoveryAvailable: Bool {
        switch state.lastFailure {
        case .transportUnavailable, .requestFailed(502, _), .requestFailed(503, _), .requestFailed(504, _): true
        default: false
        }
    }

    init(state: AppState, isDemo: Bool, manifest: BackendManifest?) {
        self.state = state
        let media = MediaStore(isDemo: isDemo, manifest: manifest)
        let feed: any ActivityProviding = isDemo ? DemoActivity() : HomelabActivity(mediaTokens: media.sessionTokens)
        _media = State(initialValue: media)
        _activity = State(initialValue: ActivityMonitor(provider: feed))
    }
    @Environment(Session.self) private var session
    @Environment(AppNavigation.self) private var navigation
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.palette) private var palette

    private var tabs: [BackendManifest.Layout.Tab] {
        if let navigation = session.backend?.manifest.layout.navigation { return navigation }
        // Demo mode and previously cached manifests predate server navigation.
        let defaults: [BackendManifest.Layout.Tab] = [
            .init(id: "home", title: "Home", symbol: "square.grid.2x2"),
            .init(id: "deployments", title: "Deployments", symbol: "arrow.triangle.2.circlepath"),
            .init(id: "health", title: "Health", symbol: "waveform.path.ecg"),
            .init(id: "media", title: "Media", symbol: "play.rectangle.on.rectangle")
        ]
        return defaults.filter { session.isDemo || $0.id == "home" || session.backend?.manifest.shows($0.id) == true }
    }

    private func destination(for id: String) -> AppTab {
        switch id {
        case "home": .home
        case "deployments": .deployments
        case "health": .health
        case "media": .media
        default: .addon(id)
        }
    }

    @ViewBuilder
    private func screen(for tab: BackendManifest.Layout.Tab) -> some View {
        @Bindable var navigation = navigation
        switch destination(for: tab.id) {
        case .home:
            NavigationStack { HomeView() }
        case .deployments:
            NavigationStack { DeploymentsView() }
        case .health:
            NavigationStack(path: $navigation.healthPath) {
                HealthView()
                    .navigationDestination(for: HealthDestination.self) { destination in
                        healthScreen(for: destination)
                    }
            }
        case .media:
            NavigationStack(path: $navigation.mediaPath) {
                MediaView()
                    .navigationDestination(for: MediaDestination.self) { destination in
                        mediaScreen(for: destination)
                    }
            }
        case .addon(let identifier):
            if let backend = session.backend {
                NavigationStack {
                    List {
                        ForEach(backend.manifest.layout.tabs[identifier] ?? [], id: \.view) { placement in
                            AddonComponents(backend: backend, view: placement.view)
                        }
                    }
                    .navigationTitle(tab.title)
                }
            }
        }
    }

    @ViewBuilder
    private func healthScreen(for destination: HealthDestination) -> some View {
        switch destination {
        case .host(let host): HostDetailView(hostName: host)
        case .logs(let host): LogsView(hostFilter: host)
        }
    }

    @ViewBuilder
    private func mediaScreen(for destination: MediaDestination) -> some View {
        switch destination {
        case .requests: MediaRequestsView()
        case .discovery(let feed): MediaDiscoveryView(feed: feed)
        case .arrivals: MediaArrivalsView()
        case .genres(let type): MediaGenresView(type: type)
        }
    }

    var body: some View {
        @Bindable var navigation = navigation

        TabView(selection: $navigation.selectedTab) {
            ForEach(tabs) { tab in
                Tab(tab.title, systemImage: tab.symbol, value: destination(for: tab.id)) {
                    screen(for: tab)
                }
            }
        }
        .toolbarBackground(
            reduceTransparency ? AnyShapeStyle(palette.surfaceRaised) : AnyShapeStyle(.ultraThinMaterial),
            for: .tabBar
        )
        .toolbarBackground(.visible, for: .tabBar)
        .safeAreaInset(edge: .top) {
            if let backend = session.backend, backend.manifest.isAdmin, backend.manifest.github != nil, recoveryAvailable {
                Button("Server unavailable · Open GitHub Actions") { showingRecovery = true }
                    .buttonStyle(.borderedProminent)
            }
        }
        .sheet(isPresented: $showingRecovery) {
            if let backend = session.backend, backend.manifest.isAdmin {
                NavigationStack { RecoveryView(backend: backend) }
            }
        }
        .environment(state)
        .environment(media)
        .environment(activity)
        .onChange(of: media.isSignedIn) { _, signedIn in
            if !signedIn { activity.forget(ActivitySourceID.mediaRequests) }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            if session.isDemo || session.backend?.manifest.github != nil { state.start() }
            // Keychain restoration must not wait for GitHub, Prometheus or Loki.
            async let refresh: Void = session.refresh()
            await media.restore()
            await refresh
        }
        .task(id: scenePhase) {
            guard scenePhase == .active, !session.isDemo else { return }
            while !Task.isCancelled {
                await session.refreshAccess()
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
            }
        }
        .onChange(of: recoveryAvailable) { _, unavailable in
            guard unavailable, session.backend?.manifest.isAdmin == true else { return }
            Task {
                if await KeychainTokenStore(account: "github-recovery").token() != nil, recoveryAvailable {
                    showingRecovery = true
                }
            }
        }
        .onChange(of: state.lastFailure) { _, failure in
            Task { await session.handleIfUnauthenticated(failure) }
        }
    }
}

extension Session {
    func displays(_ view: String) -> Bool {
        isDemo || backend?.manifest.placement(view) != nil
    }

    func options(_ view: String) -> BackendManifest.Placement.Options? {
        backend?.manifest.placement(view)?.options
    }
}

private struct AddonComponents: View {
    let backend: Backend
    let view: String
    @State private var rows: [AddonComponent] = []
    @State private var failed = false

    var body: some View {
        Section(view) {
            if failed { Button("Retry") { Task { await load() } } }
            ForEach(rows.indices, id: \.self) { index in
                let component = rows[index]
                if let detail = component.detail {
                    LabeledContent(component.label, value: detail)
                } else {
                    ComponentPill(component: component)
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        do {
            rows = try await backend.components(view)
            failed = false
        } catch { failed = true }
    }
}
