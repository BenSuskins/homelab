import HomelabCore
import SwiftUI
import WidgetKit

@main
struct HomelabApp: App {
    @State private var session: Session
    @AppStorage(AppAppearance.preferenceKey) private var appearanceRawValue = AppAppearance.system.rawValue
    @Environment(\.scenePhase) private var scenePhase

    /// Built in `init()` rather than as a default value on the property.
    ///
    /// The expression constructs three `@MainActor` types, one nested inside
    /// another, and as a stored-property initializer that crashed the Swift
    /// compiler outright — `swift-frontend` stack-dumped in SILGen, "While
    /// silgen emitStoredPropertyInitialization ... variable initialization
    /// expression of HomelabApp._session". There is no diagnostic to fix,
    /// only a code path to avoid. An explicit initializer runs the same code
    /// in the App's own `@MainActor` context and does not go near it.
    init() {
        _session = State(initialValue: Self.makeSession())
    }

    private static func makeSession() -> Session {
        let appGroup = HomelabConfiguration.iOS.appGroup ?? ""

        return Session(
            cache: SnapshotCache(appGroup: appGroup),
            writeAuthorisation: BiometricWriteAuthorisation()
        )
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(
                    AppAppearance(rawValue: appearanceRawValue)?.preferredColorScheme
                )
                .environment(session)
                .task { await session.restore() }
                .onChange(of: session.isSignedIn) { _, _ in WidgetCenter.shared.reloadAllTimelines() }
                .onChange(of: scenePhase) { _, phase in
                    // The polling loop only runs while foregrounded, because
                    // iOS suspends the process seconds after backgrounding
                    // whatever we intend.
                    switch phase {
                    case .background:
                        session.appState?.stop()
                        session.logMonitor.stopTail()
                        // Hand the widget the freshest snapshot on the way out;
                        // this is the moment it is most likely to be looked at.
                        WidgetCenter.shared.reloadAllTimelines()
                    case .active, .inactive:
                        break
                    @unknown default:
                        break
                    }
                }
        }
    }
}
