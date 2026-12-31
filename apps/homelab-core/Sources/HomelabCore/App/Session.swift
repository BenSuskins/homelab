import Foundation
import Observation

/// Restores the Homelab session on iOS and the GitHub session on macOS.
@MainActor
@Observable
public final class Session {
    public enum Phase: Equatable {
        case checking
        case signedOut(message: String?)
#if !os(iOS)
        /// Waiting for the user to type the code into github.com on any device.
        case awaitingAuthorisation(DeviceCodeGrant)
#endif
        case signedIn
    }

    public private(set) var phase: Phase = .checking
    public private(set) var isDemo = false
    private var liveHealthMonitor: HealthMonitor?
    public private(set) var appState: AppState?
    /// Who the token belongs to. Nil until the first read lands, which is fine:
    /// the profile button falls back to a glyph, so nothing waits on it.
    public private(set) var viewer: GitHubViewer?
    public private(set) var healthMonitor: HealthMonitor
    /// The Health screens on iOS. Home and macOS still read `healthMonitor`.
    public private(set) var healthScreens = HealthScreens()
    private static let healthPage = ScreenCache(name: "health")
    public private(set) var logScreens = LogScreens()
    public private(set) var deploymentScreens = DeploymentScreens()

    public let configuration: HomelabConfiguration

    private let cache: SnapshotCache
    private let writeAuthorisation: any WriteAuthorising

#if os(iOS)
    public init(cache: SnapshotCache, writeAuthorisation: any WriteAuthorising) {
        configuration = .iOS
        self.cache = cache
        self.writeAuthorisation = writeAuthorisation
        healthMonitor = HealthMonitor(cache: HealthCache(appGroup: HomelabConfiguration.iOS.appGroup ?? ""))
        healthScreens = HealthScreens(cache: Self.healthPage)
    }
#else
    private let tokens: any TokenStoring
    private let notifier: any FailureNotifying
    private let loginItem: any LoginItemControlling
    private let transport: (any GitHubTransport)?
    private var pollingTask: Task<Void, Never>?

    public init(
        configuration: HomelabConfiguration,
        tokens: any TokenStoring,
        cache: SnapshotCache,
        notifier: any FailureNotifying = SilentFailureNotifier(),
        loginItem: any LoginItemControlling = UnsupportedLoginItemService(),
        writeAuthorisation: any WriteAuthorising = AlwaysAuthorised(),
        healthMonitor: HealthMonitor = HealthMonitor(),
        transport: (any GitHubTransport)? = nil
    ) {
        self.configuration = configuration
        self.tokens = tokens
        self.cache = cache
        self.notifier = notifier
        self.loginItem = loginItem
        self.writeAuthorisation = writeAuthorisation
        self.healthMonitor = healthMonitor
        self.transport = transport
    }
#endif

    public var isSignedIn: Bool {
        if case .signedIn = phase { return true }
        return false
    }

    public func refresh() async {
        guard let appState else { return }
        async let status: Void = appState.refresh()
        async let health: Void = healthMonitor.refresh()
        _ = await (status, health)
    }

#if os(iOS)
    public private(set) var backend: Backend?

    public func refreshAccess() async {
        guard let current = backend else { return }
        do {
            let updated = try await current.refreshed()
            guard !Task.isCancelled, backend == current, updated != current else { return }
            if !updated.manifest.isAdmin {
                try? await KeychainTokenStore(account: "github-recovery").clear()
            }
            guard backend == current, !Task.isCancelled else { return }
            try await updated.saveManifest()
            guard backend == current else { return }
            appState?.stop()
            useBackend(updated)
            appState?.start()
        } catch let error as URLError where error.code == .userAuthenticationRequired {
            if backend == current, !Task.isCancelled { await signOut() }
        } catch {
            // Keep the last known manifest during an outage for Actions recovery.
        }
    }

    public func useBackend(_ connection: Backend) {
        backend = connection
        healthMonitor = HealthMonitor(provider: connection, cache: HealthCache(appGroup: configuration.appGroup ?? ""))
        healthScreens = HealthScreens(client: ScreenClient(), cache: Self.healthPage)
        logScreens.pause()
        logScreens = LogScreens(client: ScreenClient())
        deploymentScreens = DeploymentScreens(client: ScreenClient(), authorisation: writeAuthorisation)
        let manifest = connection.manifest
        let repository = manifest.repository ?? .homelab
        let client = connection.deployments
        appState = AppState(client: client, repository: repository, workflows: manifest.workflows,
                            canWrite: manifest.isAdmin, cache: cache, writeAuthorisation: writeAuthorisation)
        phase = .signedIn
        viewer = GitHubViewer(login: manifest.login)
    }
#endif

    public func restore() async {
        guard case .checking = phase else { return }

#if os(iOS)
        if let connection = await Backend.current() {
            useBackend(connection)
            return
        }
        phase = .signedOut(message: nil)
        return
#else
        guard await tokens.token() != nil else {
            phase = .signedOut(message: nil)
            return
        }
        activate()
#endif
    }

#if !os(iOS)
    public func signIn() {
        guard configuration.isConfigured else {
            phase = .signedOut(
                message: "No OAuth client ID — set HomelabConfiguration.gitHubClientID."
            )
            return
        }

        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let flow = DeviceFlow(clientID: configuration.gitHubClientID)
                let grant = try await flow.requestCode()
                try Task.checkCancellation()
                phase = .awaitingAuthorisation(grant)
                let token = try await flow.awaitToken(for: grant)
                try Task.checkCancellation()
                try await tokens.save(token)
                activate()
            } catch let failure as DeviceFlowFailure {
                abandonSignIn(with: failure.displayMessage)
            } catch {
                abandonSignIn(with: error.localizedDescription)
            }
        }
    }

    public func cancelSignIn() {
        pollingTask?.cancel()
        pollingTask = nil
        phase = .signedOut(message: nil)
    }

    private func abandonSignIn(with message: String) {
        guard !Task.isCancelled else { return }
        pollingTask = nil
        phase = .signedOut(message: message)
    }
#endif

    public func startDemo() {
        guard !isSignedIn else { return }
        isDemo = true
        liveHealthMonitor = healthMonitor
        healthMonitor = HealthMonitor(provider: DemoMonitoring())
#if os(iOS)
        healthScreens = HealthScreens(client: ScreenClient(transport: DemoHealthTransport()))
        logScreens = LogScreens(client: ScreenClient(transport: DemoLogTransport()))
        deploymentScreens = DeploymentScreens(client: ScreenClient(transport: DemoDeploymentTransport()))
#endif
        let client = GitHubClient(transport: DemoGitHubTransport())
        appState = AppState(client: client, cache: SnapshotCache(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)), writeAuthorisation: AlwaysAuthorised())
        phase = .signedIn
    }

    public func signOut() async {
#if !os(iOS)
        pollingTask?.cancel()
#endif
        appState?.stop()
        appState = nil
        viewer = nil
        if isDemo {
            logScreens.pause()
            if let liveHealthMonitor { healthMonitor = liveHealthMonitor }
            liveHealthMonitor = nil
#if os(iOS)
            healthScreens = HealthScreens(cache: Self.healthPage)
            logScreens = LogScreens()
            deploymentScreens = DeploymentScreens()
#endif
            isDemo = false
        } else {
#if os(iOS)
            logScreens.pause()
            await backend?.disconnect()
            backend = nil
            for account in ["plex-library", "seerr-session", "qbittorrent-session", "github-recovery"] {
                try? await KeychainTokenStore(account: account).clear()
            }
            cache.clear()
            let health = HealthCache(appGroup: configuration.appGroup ?? "")
            health.clear()
            health.servicesOnly.clear()
            healthMonitor = HealthMonitor(cache: health)
            Self.healthPage.clear()
            healthScreens = HealthScreens()
            logScreens = LogScreens()
            deploymentScreens = DeploymentScreens()
#else
            try? await tokens.clear()
#endif
        }
        phase = .signedOut(message: nil)
    }

    /// A 401 mid-session means the grant was revoked on github.com. Drop
    /// straight back to sign-in rather than sitting behind a permanent error
    /// banner that no amount of retrying will clear.
    ///
    /// `credentialUnavailable` deliberately does *not* land here. The Keychain
    /// item is `WhenUnlockedThisDeviceOnly`, so a poll that overlaps the screen
    /// locking reads nothing — and signing out on that wipes the token, which
    /// is why the app used to ask for a fresh sign-in roughly once a day.
    public func handleIfUnauthenticated(_ failure: GitHubFailure?) async {
        guard isSignedIn, failure?.requiresReauthentication == true else { return }
        await signOut()
    }

#if !os(iOS)
    private func activate() {
        let client = GitHubClient(transport: transport ?? URLSessionTransport(tokens: tokens))
        appState = AppState(
            client: client,
            cache: cache,
            notifier: notifier,
            loginItem: loginItem,
            writeAuthorisation: writeAuthorisation
        )
        phase = .signedIn

        // Fire and forget: the account's name and avatar are decoration on a
        // button, so a failure here must not hold up a session that is
        // otherwise perfectly usable.
        Task { [weak self] in
            let viewer = try? await client.viewer()
            self?.viewer = viewer
        }
    }
#endif
}
