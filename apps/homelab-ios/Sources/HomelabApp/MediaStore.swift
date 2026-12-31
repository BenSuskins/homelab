import HomelabCore
import Observation
import SwiftUI
import UIKit

/// Holds what the media screens have loaded and this person's sign-ins. The server decides
/// everything that is shown.
@Observable @MainActor
final class MediaStore {
    let isDemo: Bool
    /// Every media screen loads through this, so that each uses the same sign-in.
    let screens: ScreenClient
    private let library: LibraryClient
    private let transport: any ServerTransport
    private let sessionTokens: any TokenStoring
    private let libraryTokens: any TokenStoring
    private let libraryCredential: LibraryCredential
    private let usesCatalogue: Bool
    private let usesLibrary: Bool

    private enum Access { case checking, signedOut, signedIn }
    private var access = Access.checking
    var isRestoring: Bool { access == .checking }
    var isSignedIn: Bool { access == .signedIn }
    var hasLibraryAccess: Bool { libraryCredential.token != nil }
    var credentialWarning: LibraryCredential.Warning? { libraryCredential.warning }
    /// Changes with every sign-out, so that late answers for the previous person are dropped.
    private var sessionID = UUID()

    private(set) var signInPrompt: SignInPrompt?
    private(set) var signInGrant: SignInGrant?
    private(set) var failure: String?

    private var arrivalLoad: UUID?
    private(set) var arrivals: [LibraryArrival]?
    private(set) var noArrivals = ""
    private(set) var arrivalsFailure: String?

    private(set) var discover: DiscoverPage?
    private(set) var discoverFailure: String?
    /// Pages of titles and genres, and why some didn't load, by their paths.
    private(set) var titles: [String: TitlesPage] = [:]
    private(set) var genres: [String: GenresPage] = [:]
    private(set) var pageFailures: [String: String] = [:]
    private var loadingPages: Set<String> = []
    private(set) var suggestions: SuggestionsPage?

    /// The counts for downloads and requests. Downloads need no sign-in to media.
    private(set) var activity: ActivityPage?
    private(set) var activityFailure: String?

    private var lastSearch = ""
    private(set) var isSearching = false
    private(set) var searchPage: SearchPage?
    private(set) var searchFailure: String?

    /// This person's latest requests. The Requests screen loads its own pages.
    private(set) var requests: RequestsPage?
    private(set) var requestsFailure: String?
    private(set) var requestsRevision = 0
    private(set) var cards: [String: MediaTitle] = [:]

    init(isDemo: Bool = false, manifest: BackendManifest? = nil) {
        self.isDemo = isDemo
        usesCatalogue = isDemo || ["media.discovery", "media.requests", "media.my_requests"].contains {
            manifest?.placement($0) != nil
        }
        usesLibrary = !isDemo && manifest?.placement("media.recently_added") != nil
        let preferences = UserDefaults.standard
        let identifierKey = "plex.clientIdentifier"
        let device = preferences.string(forKey: identifierKey) ?? UUID().uuidString
        preferences.set(device, forKey: identifierKey)
        #if targetEnvironment(simulator)
        let libraryTokens: any TokenStoring = InMemoryTokenStore()
        let tokens: any TokenStoring = InMemoryTokenStore()
        #else
        let libraryTokens: any TokenStoring = KeychainTokenStore(account: "plex-library")
        let tokens: any TokenStoring = KeychainTokenStore(account: "seerr-session")
        #endif
        let sessionTokens: any TokenStoring = isDemo ? InMemoryTokenStore(token: "demo") : tokens
        let transport: any ServerTransport = isDemo ? DemoMediaTransport() : HomelabTransport()
        self.sessionTokens = sessionTokens
        self.libraryTokens = libraryTokens
        self.transport = transport
        libraryCredential = LibraryCredential(store: libraryTokens)
        library = LibraryClient(transport: transport, device: device)
        screens = ScreenClient(transport: transport, session: sessionTokens)
    }

    func restore() async {
        guard isRestoring else { return }
        let savedSession = usesCatalogue ? await sessionTokens.token() != nil : false
        let savedLibraryToken = usesLibrary && (!usesCatalogue || savedSession) ? await libraryTokens.token() : nil
        // If the scene became inactive, the next activation can retry the check.
        guard !Task.isCancelled, isRestoring else { return }
        libraryCredential.restore(savedLibraryToken)
        access = (savedSession || savedLibraryToken != nil) ? .signedIn : .signedOut
        if savedSession { await refreshRequests() }
    }
}

// MARK: Sign-in

extension MediaStore {
    func loadSignInPrompt() async {
        guard !isDemo, signInPrompt == nil else { return }
        failure = nil
        do { signInPrompt = try await library.signInPrompt() }
        catch { failure = screenMessage(error) }
    }

    func beginSignIn() async -> URL? {
        failure = nil
        do {
            let grant = try await library.beginSignIn()
            signInGrant = grant
            return grant.link.url
        } catch {
            failure = screenMessage(error)
            return nil
        }
    }

    func pollSignIn() async -> String? {
        guard let signInGrant else { return nil }
        do { return try await library.token(for: signInGrant) }
        catch {
            failure = screenMessage(error)
            self.signInGrant = nil
            return nil
        }
    }

    /// Finishes the sign-in once the person approves it in the browser.
    func waitForSignIn() async {
        guard let grant = signInGrant else { return }
        while !Task.isCancelled, signInGrant?.id == grant.id {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if let token = await pollSignIn() {
                await completeSignIn(using: token)
                return
            }
        }
    }

    func completeSignIn(using token: String) async {
        do {
            if usesCatalogue { _ = try await screens.post("media/session", form: ["token": token]) }
            signInGrant = nil
            await libraryCredential.save(token)
            access = .signedIn
            await refreshRequests()
        } catch {
            failure = screenMessage(error)
            signInGrant = nil
        }
    }

    func signOut() async {
        failure = nil
        do {
            if usesCatalogue {
                try await screens.post("media/session/end")
                try await sessionTokens.clear()
            }
            clearSessionContent()
            await libraryCredential.clear()
        } catch {
            failure = message(for: error)
        }
    }

    func retryLibraryTokenRemoval() async {
        await libraryCredential.retryClear()
    }

    /// Words a failure for the person, and signs them out if the server asked for that.
    func message(for error: Error) -> String {
        if (error as? ScreenFailure)?.needsSignIn == true { clearSessionContent() }
        return screenMessage(error)
    }

    private func clearSessionContent() {
        access = .signedOut
        sessionID = UUID()
        titles = [:]
        genres = [:]
        pageFailures = [:]
        loadingPages = []
        suggestions = nil
        activity = nil
        activityFailure = nil
        lastSearch = ""
        isSearching = false
        searchPage = nil
        searchFailure = nil
        requests = nil
        requestsFailure = nil
        cards = [:]
        libraryCredential.restore(nil)
        arrivals = nil
        arrivalsFailure = nil
        arrivalLoad = nil
    }

    /// Loads a screen. The result is nil if this person signed out or left before it arrived.
    private func load<Screen: Decodable & Sendable>(_ path: String, using client: ScreenClient? = nil) async throws -> Screen? {
        guard isSignedIn else { return nil }
        let session = sessionID
        do {
            let screen: Screen = try await (client ?? screens).load(path)
            return session == sessionID && !Task.isCancelled ? screen : nil
        } catch {
            guard session == sessionID, !Task.isCancelled else { return nil }
            throw error
        }
    }
}

// MARK: Library

extension MediaStore {
    func refreshArrivals(onlyMissing: Bool = false) async {
        guard usesLibrary, let token = libraryCredential.token, isSignedIn, arrivalLoad == nil,
              !onlyMissing || arrivals == nil else { return }
        let load = UUID()
        arrivalLoad = load
        arrivalsFailure = nil
        defer { if arrivalLoad == load { arrivalLoad = nil } }
        do {
            let page = try await library.page(token: token)
            guard arrivalLoad == load, !Task.isCancelled else { return }
            arrivals = page.arrivals
            noArrivals = page.empty
        } catch {
            guard arrivalLoad == load, !Task.isCancelled else { return }
            arrivalsFailure = screenMessage(error)
        }
    }

    func artwork(for arrival: LibraryArrival) async -> UIImage? {
        guard isSignedIn, let token = libraryCredential.token,
              let data = try? await library.artwork(for: arrival, token: token),
              isSignedIn, !Task.isCancelled else { return nil }
        return UIImage(data: data)
    }

    func title(for arrival: LibraryArrival) async -> MediaTitle? {
        guard usesCatalogue, let path = arrival.match else { return nil }
        let page: MatchPage? = try? await load(path)
        return page?.title
    }
}

// MARK: Discovery and search

extension MediaStore {
    func refreshDiscovery(onlyMissing: Bool = false) async {
        guard usesCatalogue, isSignedIn else { return }
        discoverFailure = nil
        if discover == nil || !onlyMissing {
            do { discover = try await load(DiscoverPage.path) ?? discover }
            catch { discoverFailure = message(for: error) }
        }
        await withTaskGroup(of: Void.self) { group in
            for section in discover?.sections ?? [] {
                group.addTask { await self.refreshTitles(section.featured, onlyMissing: onlyMissing) }
            }
        }
    }

    func refreshTitles(_ path: String, onlyMissing: Bool = false) async {
        if onlyMissing, titles[path] != nil { return }
        if let page: TitlesPage = await reload(path) { titles[path] = page }
    }

    func refreshGenres(_ path: String) async {
        if let page: GenresPage = await reload(path) { genres[path] = page }
    }

    /// Keeps the failure for the screen to show. The result is nil then, or if it is already loading.
    private func reload<Page: Decodable & Sendable>(_ path: String) async -> Page? {
        guard isSignedIn, loadingPages.insert(path).inserted else { return nil }
        defer { loadingPages.remove(path) }
        pageFailures[path] = nil
        do { return try await load(path) }
        catch {
            pageFailures[path] = message(for: error)
            return nil
        }
    }

    func page(_ path: String) async throws -> TitlesPage? { try await load(path) }

    func refreshSuggestions() async {
        guard usesCatalogue, !isDemo, let path = discover?.suggestions else { return }
        let page: SuggestionsPage? = try? await load(path, using: ScreenClient(
            transport: transport, headers: library.headers(token: libraryCredential.token), session: sessionTokens
        ))
        if let page { suggestions = page }
    }

    func search(_ query: String) async {
        lastSearch = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let search = lastSearch
        searchFailure = nil
        guard isSignedIn, !search.isEmpty else {
            isSearching = false
            searchPage = nil
            return
        }
        isSearching = true
        do {
            let page: SearchPage? = try await load(SearchPage.path(for: search))
            guard let page, lastSearch == search else { return }
            searchPage = page
        } catch {
            guard lastSearch == search else { return }
            searchPage = nil
            searchFailure = message(for: error)
        }
        isSearching = false
    }
}

// MARK: Titles and requests

extension MediaStore {
    func refreshActivity() async {
        guard !isRestoring else { return }
        let session = sessionID
        activityFailure = nil
        do {
            let page: ActivityPage = try await screens.load(ActivityPage.path)
            if session == sessionID, !Task.isCancelled { activity = page }
        } catch {
            if session == sessionID, !Task.isCancelled { activityFailure = message(for: error) }
        }
    }

    func titlePage(_ path: String) async throws -> TitlePage? { try await load(path) }

    func requestsPage(_ path: String) async throws -> RequestsPage? { try await load(path) }

    func refreshRequests() async {
        guard usesCatalogue, isSignedIn else { return }
        requestsFailure = nil
        do {
            guard let page: RequestsPage = try await load(RequestsPage.path) else { return }
            requests = page
            requestsRevision += 1
        } catch {
            requestsFailure = message(for: error)
        }
    }

    func loadCard(for request: RequestsPage.Request) async {
        guard let path = request.card, cards[path] == nil else { return }
        let card: MediaTitle? = try? await load(path)
        if let card { cards[path] = card }
    }

    /// Makes or edits a request. The notice is nil when everything was accepted.
    func submit(_ order: Order, to form: OrderForm) async throws -> String? {
        guard !isDemo else { return nil }
        let notice = try await screens.post(form.path, form: order)
        await refreshAfterChange()
        return notice?.message
    }

    func perform(_ action: ScreenAction) async throws {
        guard !isDemo, let path = action.path else { return }
        try await screens.post(path)
        await refreshAfterChange()
        await refreshArrivals()
    }

    func copiesPage(_ path: String) async throws -> CopiesPage? { try await load(path) }

    func seasonPage(_ path: String) async throws -> SeasonCopiesPage? { try await load(path) }

    /// Starts work on the server and reports on it until it ends.
    func follow(_ action: ScreenAction, report: (ScreenProgress) -> Void) async throws {
        guard !isDemo, let path = action.path else { return }
        var progress: ScreenProgress = try await screens.submit(path)
        report(progress)
        while let next = progress.next {
            try await Task.sleep(for: progress.delay)
            progress = try await screens.load(next)
            report(progress)
        }
    }

    /// Starts an interactive search and reports on it until every source has answered.
    func browse(_ path: String, report: (ReleasesPage) -> Void) async throws {
        guard !isDemo else { return }
        var page: ReleasesPage = try await screens.submit(path)
        report(page)
        while let next = page.progress.next {
            try await Task.sleep(for: page.progress.delay)
            guard let latest: ReleasesPage = try await load(next) else { return }
            page = latest
            report(page)
        }
    }

    private func refreshAfterChange() async {
        cards = [:]
        async let requests: Void = refreshRequests()
        async let discovery: Void = refreshDiscovery()
        if !lastSearch.isEmpty { await search(lastSearch) }
        _ = await (requests, discovery)
    }
}
