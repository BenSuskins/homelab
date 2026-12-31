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

enum MediaDestination: Hashable {
    case downloads
    case requests
    case suggestions
    case titles(DiscoverPage.Row)
    case arrivals
    case genres(DiscoverPage.Row)

    /// The server names a screen by its place in the layout.
    init?(view: String) {
        switch view {
        case "media.downloads": self = .downloads
        case "media.requests": self = .requests
        default: return nil
        }
    }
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

    /// Goes to a place that the server or a widget names with the app's own scheme.
    func open(_ place: URL) {
        guard place.scheme == "homelab" else { return }
        let details = URLComponents(url: place, resolvingAgainstBaseURL: false)?.queryItems
        func detail(_ name: String) -> String? { details?.first { $0.name == name }?.value }
        switch place.host {
        case "home": selectedTab = .home
        case "deployments": selectedTab = .deployments
        case "health": openHealth()
        case "host": openHealth(detail("name").map(HealthDestination.host))
        case "logs": openHealth(.logs(detail("host")))
        case "media": selectedTab = .media
        default: break
        }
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
            .onOpenURL { navigation.open($0) }
    }

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .checking:
            HomeSkeleton()
        case .signedOut(let message):
            SignInView(message: message)
        case .signedIn:
            SignedInView(isDemo: session.isDemo, manifest: session.backend?.manifest)
        }
    }
}

private struct SignedInView: View {
    @State private var media: MediaStore
    @State private var events: HomeEventFeed
    @State private var showingRecovery = false

    private var recoveryAvailable: Bool { session.homeScreens.isServerDown }

    init(isDemo: Bool, manifest: BackendManifest?) {
        _media = State(initialValue: MediaStore(isDemo: isDemo, manifest: manifest))
        _events = State(initialValue: HomeEventFeed(provider: isDemo ? DemoEvents() : HomelabEvents()))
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
            .init(id: "deployments", title: "Deployments", symbol: "shippingbox"),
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
                    .scrollContentBackground(.hidden)
                    .screenBackground()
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
        case .downloads: DownloadsView(screens: media.screens)
        case .requests: MediaRequestsView()
        case .suggestions: MediaSuggestionsView()
        case .titles(let row): MediaTitlesView(row: row)
        case .arrivals: MediaArrivalsView()
        case .genres(let row): MediaGenresView(row: row)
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
                    .buttonStyle(.homelabProminent)
                    .padding(.horizontal, Metrics.gutter)
            }
        }
        .sheet(isPresented: $showingRecovery) {
            if let backend = session.backend, backend.manifest.isAdmin {
                NavigationStack { RecoveryView(backend: backend).sheetCloseButton() }
            }
        }
        .environment(media)
        .environment(events)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await media.restore()
        }
        // Runs on every tab, because it is also how the app notices that the server is away.
        .task(id: Watch(isActive: scenePhase == .active, home: ObjectIdentifier(session.homeScreens))) {
            guard scenePhase == .active else { return }
            await session.homeScreens.follow()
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
        .onChange(of: session.homeScreens.isSignedOut) { _, isSignedOut in
            // The server is asked once more, and signs this phone out if it agrees.
            if isSignedOut { Task { await session.refreshAccess() } }
        }
    }

    /// A new sign-in or a changed layout replaces the screens, and starts the watch again.
    private struct Watch: Equatable {
        let isActive: Bool
        let home: ObjectIdentifier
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
