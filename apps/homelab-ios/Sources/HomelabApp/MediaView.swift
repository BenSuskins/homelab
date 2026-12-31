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
    private(set) var titles: [String: TitlesPage] = [:]
    private(set) var genres: [String: GenresPage] = [:]
    private(set) var rowFailures: [String: String] = [:]
    private var loadingRows: Set<String> = []
    private(set) var shelves: [SuggestionsPage.Shelf] = []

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
        rowFailures = [:]
        loadingRows = []
        shelves = []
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
            for row in discover?.rows ?? [] {
                group.addTask { await self.refresh(row, onlyMissing: onlyMissing) }
            }
        }
    }

    func refresh(_ row: DiscoverPage.Row, onlyMissing: Bool = false) async {
        if onlyMissing, titles[row.path] != nil || genres[row.path] != nil { return }
        guard isSignedIn, loadingRows.insert(row.path).inserted else { return }
        defer { loadingRows.remove(row.path) }
        rowFailures[row.path] = nil
        do {
            if row.genres {
                if let page: GenresPage = try await load(row.path) { genres[row.path] = page }
            } else if let page: TitlesPage = try await load(row.path) {
                titles[row.path] = page
            }
        } catch {
            rowFailures[row.path] = message(for: error)
        }
    }

    func page(_ path: String) async throws -> TitlesPage? { try await load(path) }

    func refreshSuggestions() async {
        guard usesCatalogue, !isDemo, let path = discover?.suggestions else { return }
        let page: SuggestionsPage? = try? await load(path, using: ScreenClient(
            transport: transport, headers: library.headers(token: libraryCredential.token), session: sessionTokens
        ))
        if let page { shelves = page.shelves }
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

func screenMessage(_ error: Error) -> String {
    (error as? ScreenFailure)?.message ?? "The Homelab server did not answer. Check your connection."
}

struct MediaView: View {
    @Environment(Session.self) private var session
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.openURL) private var openURL
    @State private var query = ""
    @FocusState private var searchIsFocused: Bool
    @State private var searchGroup = ""
    @State private var selection: MediaTitle?
    @State private var isShowingProfile = false
    @State private var arrivalSelection: LibraryArrival?

    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if media.credentialWarning == .saveFailed {
                    Text("You may need to sign in again after restarting because the sign-in could not be saved.")
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.negative)
                }
                if media.isSignedIn && session.displays("media.discovery") { searchField }
                if !media.isDemo && session.displays("media.downloads") && !hasQuery {
                    NavigationLink { DownloadsView() } label: {
                        DashboardLinkLabel(title: "Downloads", detail: "Queue and speed limits", symbol: "arrow.down.circle")
                    }
                    .buttonStyle(.plain)
                }
                if media.isRestoring {
                    LoadingRow("Restoring media session…")
                } else if media.isSignedIn {
                    if hasQuery { searchSection } else { browseSections }
                } else if offersSignIn {
                    signInCard.task { await media.loadSignInPrompt() }
                }
            }
            .screenMargins()
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .pinnedHeader {
            ScreenHeader(
                title: "Media",
                profileAction: { isShowingProfile = true }
            )
        }
        .task(id: SearchTask(query: query, isSignedIn: media.isSignedIn)) {
            guard media.isSignedIn else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            await media.search(query)
        }
        .task(id: media.signInGrant?.id) {
            guard let grant = media.signInGrant else { return }
            while !Task.isCancelled, media.signInGrant?.id == grant.id {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if let token = await media.pollSignIn() {
                    await media.completeSignIn(using: token)
                    return
                }
            }
        }
        .task(id: media.isSignedIn) {
            await media.refreshDiscovery(onlyMissing: true)
        }
        .task(id: [media.requestsRevision, media.hasLibraryAccess ? 1 : 0, media.discover == nil ? 0 : 1]) {
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            if session.displays("media.discovery") { await media.refreshSuggestions() }
        }
        .task(id: media.hasLibraryAccess) { await media.refreshArrivals(onlyMissing: true) }
        .refreshable {
            if hasQuery {
                await media.search(query)
            } else {
                async let requests: Void = media.refreshRequests()
                async let arrivals: Void = media.refreshArrivals()
                async let discovery: Void = media.refreshDiscovery()
                _ = await (arrivals, requests)
                await discovery
            }
        }
        .sheet(item: $arrivalSelection) { arrival in
            NavigationStack { MediaArrivalDetailView(arrival: arrival, media: media) }
                .presentationDetents([.large])
        }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
        .sheet(item: $selection) { title in
            NavigationStack { MediaDetailView(title: title, media: media) }
                .presentationDetents([.large])
        }
    }

    private struct SearchTask: Equatable {
        let query: String
        let isSignedIn: Bool
    }

    private var offersSignIn: Bool {
        session.displays("media.discovery") || session.displays("media.requests")
            || session.displays("media.recently_added")
    }

    @ViewBuilder private var browseSections: some View {
        if session.displays("media.recently_added"), media.hasLibraryAccess { arrivalsSection }
        if session.displays("media.discovery") {
            ForEach(media.shelves) { shelf in
                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                    SectionHeader(shelf.title)
                    posterStrip(shelf.titles)
                }
            }
            if let failure = media.discoverFailure {
                RequestFailure(message: failure) { await media.refreshDiscovery() }
            }
            ForEach(media.discover?.rows ?? []) { row in
                if row.genres { genreSection(row) } else { titlesSection(row) }
            }
        }
        if session.displays("media.requests") { requestsLink }
    }

    private var signInCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                if let prompt = media.signInPrompt {
                    Label(prompt.title, systemImage: prompt.symbol)
                        .font(Typeface.headline)
                        .foregroundStyle(palette.textPrimary)
                    Text(prompt.message)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                    signInButton(prompt)
                } else if media.failure == nil {
                    LoadingRow("Loading sign-in…")
                } else {
                    Button("Try again") { Task { await media.loadSignInPrompt() } }
                        .buttonStyle(.homelabCompact)
                }
                if let failure = media.failure {
                    Text(failure).font(Typeface.footnote).foregroundStyle(palette.negative)
                }
            }
        }
    }

    @ViewBuilder
    private func signInButton(_ prompt: SignInPrompt) -> some View {
        if let grant = media.signInGrant {
            Text(grant.waiting)
                .font(Typeface.caption.weight(.semibold))
                .foregroundStyle(palette.textPrimary)
            Link(destination: grant.link.url) {
                Label(grant.link.label, systemImage: grant.link.symbol)
            }
            .buttonStyle(.homelabProminent)
        } else {
            Button {
                Task {
                    if let url = await media.beginSignIn() { openURL(url) }
                }
            } label: {
                Label(prompt.button, systemImage: "person.badge.key")
            }
            .buttonStyle(.homelabProminent)
        }
    }

    @ViewBuilder private var searchSection: some View {
        if let failure = media.searchFailure {
            RequestFailure(message: failure) { await media.search(query) }
        } else if let page = media.searchPage, let first = page.groups.first {
            let group = page.groups.first { $0.label == searchGroup } ?? first
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                Picker("Media type", selection: Binding(get: { group.label }, set: { searchGroup = $0 })) {
                    ForEach(page.groups) { Text($0.label).tag($0.label) }
                }
                .pickerStyle(.segmented)
                if media.isSearching {
                    LoadingRow("Searching…")
                } else if group.titles.isEmpty {
                    EmptyState(title: group.empty.title, message: group.empty.message, symbol: group.empty.symbol)
                } else {
                    LazyVGrid(columns: posterColumns(for: textSize), alignment: .leading, spacing: 20) {
                        ForEach(group.titles) { title in
                            Button { selection = title } label: { MediaPosterTile(title: title) }
                                .buttonStyle(.plain)
                        }
                    }
                }
            }
        } else {
            LoadingRow("Searching…")
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(palette.textTertiary)
            TextField(media.discover?.search ?? "Search", text: $query)
                .focused($searchIsFocused)
                .autocorrectionDisabled(false)
                .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
                    searchIsFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(palette.textTertiary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .font(Typeface.body)
        .controlField()
        .accessibilityElement(children: .contain)
    }

    private var requestsLink: some View {
        NavigationLink(value: MediaDestination.requests) {
            DashboardLinkLabel(
                title: "Your requests",
                detail: media.requests.flatMap { $0.summary.empty ? nil : $0.summary.detail },
                symbol: "list.bullet"
            )
        }
        .buttonStyle(.plain)
    }

    private var arrivalsSection: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("What’s New") {
                if media.arrivals?.isEmpty == false {
                    seeAll(.arrivals, label: "See all recent additions")
                }
            }
            if let failure = media.arrivalsFailure {
                RequestFailure(message: failure) {
                    await media.refreshArrivals()
                }
            }
            if let arrivals = media.arrivals {
                if arrivals.isEmpty {
                    Text(media.noArrivals)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(arrivals.prefix(session.options("media.recently_added")?.limit ?? Int.max)) { arrival in
                                Button { arrivalSelection = arrival } label: {
                                    PosterTile(title: arrival.title,
                                               subtitle: arrival.subtitle) {
                                        LibraryPoster(arrival: arrival)
                                    }
                                    .frame(width: 112)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .fullWidthStrip()
                }
            } else if media.arrivalsFailure == nil {
                LoadingRow("Loading recent additions…")
            }
        }
    }

    private func seeAll(_ destination: MediaDestination, label: String) -> some View {
        NavigationLink(value: destination) {
            Text("See all")
                .font(Typeface.caption.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(label)
    }

    private func titlesSection(_ row: DiscoverPage.Row) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            let titles = media.titles[row.path]?.titles
            SectionHeader(row.title) {
                if titles?.isEmpty == false { seeAll(.titles(row), label: "See all \(row.title.lowercased())") }
            }
            if let failure = media.rowFailures[row.path] {
                RequestFailure(message: failure) { await media.refresh(row) }
            }
            if let titles {
                if titles.isEmpty {
                    Text("No suggestions available.")
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                } else {
                    posterStrip(titles)
                }
            } else if media.rowFailures[row.path] == nil {
                LoadingRow("Loading suggestions…")
            }
        }
    }

    private func posterStrip(_ titles: [MediaTitle]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(titles.prefix(session.options("media.discovery")?.limit ?? Int.max)) { title in
                    Button { selection = title } label: {
                        MediaPosterTile(title: title)
                            .frame(width: 112)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .fullWidthStrip()
    }

    private func genreSection(_ row: DiscoverPage.Row) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            let genres = media.genres[row.path]?.genres
            SectionHeader(row.title) {
                if genres?.isEmpty == false { seeAll(.genres(row), label: "See all \(row.title)") }
            }
            if let failure = media.rowFailures[row.path] {
                RequestFailure(message: failure) { await media.refresh(row) }
            }
            if let genres {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(genres) { genre in
                            NavigationLink(value: MediaDestination.titles(genre.row)) {
                                GenreTile(genre: genre)
                                    .frame(width: 150)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .fullWidthStrip()
            } else if media.rowFailures[row.path] == nil {
                LoadingRow("Loading genres…")
            }
        }
    }
}

private struct GenreTile: View {
    @Environment(\.palette) private var palette
    let genre: GenresPage.Genre

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MediaArtwork(path: genre.image, aspectRatio: 16.0 / 9, size: "w342")
            Text(genre.title)
                .font(Typeface.caption.weight(.semibold))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

struct MediaGenresView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    let row: DiscoverPage.Row

    var body: some View {
        ScrollView {
            if let genres = media.genres[row.path]?.genres, !genres.isEmpty {
                LazyVGrid(columns: posterColumns(for: textSize), alignment: .leading, spacing: 20) {
                    ForEach(genres) { genre in
                        NavigationLink(value: MediaDestination.titles(genre.row)) {
                            GenreTile(genre: genre)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .screenMargins()
            } else if let failure = media.rowFailures[row.path] {
                RequestFailure(message: failure) { await media.refresh(row) }
                    .padding(.horizontal, Metrics.gutter)
            } else {
                LoadingRow("Loading genres…")
                    .task { await media.refresh(row) }
            }
        }
        .pinnedHeader {
            ScreenHeader(title: row.title, backTitle: "Media", onBack: { dismiss() })
        }
    }
}

struct MediaArrivalsView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var selection: LibraryArrival?

    private var columns: [GridItem] { posterColumns(for: textSize) }

    var body: some View {
        ScrollView {
            if let arrivals = media.arrivals, !arrivals.isEmpty {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    ForEach(arrivals) { arrival in
                        Button { selection = arrival } label: {
                            PosterTile(title: arrival.title,
                                       subtitle: arrival.subtitle) {
                                LibraryPoster(arrival: arrival)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .screenMargins()
            } else if let failure = media.arrivalsFailure {
                RequestFailure(message: failure) {
                    await media.refreshArrivals()
                }
                .padding(.horizontal, Metrics.gutter)
            } else {
                LoadingRow("Loading recent additions…")
                    .task { await media.refreshArrivals() }
            }
        }
        .pinnedHeader {
            ScreenHeader(title: "What’s New", backTitle: "Media", onBack: { dismiss() })
        }
        .sheet(item: $selection) { arrival in
            NavigationStack { MediaArrivalDetailView(arrival: arrival, media: media) }
                .presentationDetents([.large])
        }
    }
}

struct MediaTitlesView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize

    let row: DiscoverPage.Row
    @State private var titles: [MediaTitle]?
    @State private var empty: ScreenEmpty?
    @State private var next: String?
    @State private var failedPath: String?
    @State private var failure: String?
    @State private var isLoading = false
    @State private var selection: MediaTitle?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if media.isRestoring {
                    LoadingRow("Restoring media session…")
                } else if !media.isSignedIn {
                    EmptyState(title: "Media is signed out", message: "Return to Media to sign in.")
                } else {
                    content
                }
            }
            .screenMargins()
        }
        .pinnedHeader {
            ScreenHeader(title: row.title, backTitle: "Media", onBack: { dismiss() })
        }
        .task(id: media.isSignedIn) { if titles == nil { await load(row.path) } }
        .refreshable { await load(row.path) }
        .sheet(item: $selection) { title in
            NavigationStack { MediaDetailView(title: title, media: media) }
                .presentationDetents([.large])
        }
    }

    @ViewBuilder private var content: some View {
        let shown = titles ?? media.titles[row.path]?.titles ?? []
        if !shown.isEmpty {
            LazyVGrid(columns: posterColumns(for: textSize), alignment: .leading, spacing: 20) {
                ForEach(shown) { title in
                    Button { selection = title } label: { MediaPosterTile(title: title) }
                        .buttonStyle(.plain)
                }
            }
        } else if let empty, failure == nil {
            EmptyState(title: empty.title, message: empty.message, symbol: empty.symbol)
        }
        if let failure, let failedPath {
            RequestFailure(message: failure) { await load(failedPath) }
        } else if isLoading {
            LoadingRow("Loading titles…")
        } else if let next {
            Button("Load more") { Task { await load(next) } }
                .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private func load(_ path: String) async {
        guard media.isSignedIn, !isLoading else { return }
        isLoading = true
        failure = nil
        failedPath = nil
        defer { isLoading = false }
        do {
            guard let page = try await media.page(path) else { return }
            var updated = path == row.path ? [] : (titles ?? [])
            var seen = Set(updated.map(\.id))
            updated.append(contentsOf: page.titles.filter { seen.insert($0.id).inserted })
            titles = updated
            next = page.next
            empty = page.empty
        } catch {
            failure = media.message(for: error)
            failedPath = path
        }
    }
}

private struct MediaPosterTile: View {
    let title: MediaTitle

    var body: some View {
        PosterTile(title: title.title) {
            MediaArtwork(path: title.poster, aspectRatio: 2.0 / 3)
                .overlay {
                    if let badge = title.badge {
                        MediaCoverBadgeView(badge: badge)
                    }
                }
        }
        .accessibilityLabel(title.title)
    }
}

private struct MediaCoverBadgeView: View {
    @Environment(\.palette) private var palette
    let badge: AddonComponent

    var body: some View {
        Color.clear
            .overlay(alignment: .topTrailing) {
                Image(systemName: badge.symbol)
                    .font(Typeface.badgeSymbol)
                    .foregroundStyle(palette.canvas)
                    .frame(width: 32, height: 32)
                    .background(badge.tint(palette), in: Circle())
                    .padding(8)
            }
            .overlay(alignment: .bottomLeading) {
                Text(badge.label)
                    .font(Typeface.badge)
                    .foregroundStyle(palette.canvas)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(badge.tint(palette), in: Capsule())
                    .padding(8)
            }
            .accessibilityHidden(true)
    }
}

private struct PosterTile<Artwork: View>: View {
    @Environment(\.palette) private var palette
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let artwork: () -> Artwork

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            artwork()
                .fixedSize(horizontal: false, vertical: true)
            Text(title)
                .font(Typeface.caption.weight(.semibold))
                .foregroundStyle(palette.textPrimary)
                .multilineTextAlignment(.leading)
                .lineLimit(2, reservesSpace: true)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle)
                    .font(Typeface.caption)
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
    }
}

private struct LibraryPoster: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @State private var image: UIImage?
    let arrival: LibraryArrival

    var body: some View {
        Rectangle()
            .fill(palette.surfaceRaised)
            .aspectRatio(2.0 / 3, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "film").foregroundStyle(palette.textTertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Metrics.innerCorner))
            .accessibilityHidden(true)
            .task(id: arrival.id) { image = await media.artwork(for: arrival) }
    }
}

private struct MediaArrivalDetailView: View {
    let arrival: LibraryArrival
    let media: MediaStore
    @State private var title: MediaTitle?

    var body: some View {
        MediaDetailView(title: title, name: arrival.title, media: media, arrival: arrival)
            .task(id: arrival.id) { title = await media.title(for: arrival) }
    }
}

private func posterColumns(for textSize: DynamicTypeSize) -> [GridItem] {
    textSize.isAccessibilitySize
        ? [GridItem(.flexible())]
        : [GridItem(.adaptive(minimum: 100, maximum: 170), spacing: 12)]
}

struct MediaRequestsView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var path = RequestsPage.path
    @State private var page: RequestsPage?
    @State private var requests: [RequestsPage.Request] = []
    @State private var next: String?
    @State private var failure: String?
    @State private var load: UUID?
    @State private var selection: RequestsPage.Request?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                if media.isRestoring {
                    LoadingRow("Restoring media session…")
                } else if !media.isSignedIn {
                    EmptyState(title: "Media is signed out", message: "Return to Media to sign in.")
                } else {
                    ForEach(page?.filters ?? []) { filter in picker(filter) }
                    if let failure { RequestFailure(message: failure) { await reload() } }
                    list
                }
            }
            .screenMargins()
        }
        .pinnedHeader {
            HStack(spacing: 12) {
                ScreenHeader(title: page?.title ?? "Your requests", backTitle: "Media", onBack: { dismiss() })
                if media.isSignedIn {
                    Button {
                        Task { await reload() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Refresh requests")
                    .disabled(load != nil)
                }
            }
        }
        .sheet(item: $selection, onDismiss: { Task { await reload() } }) { request in
            NavigationStack {
                MediaDetailView(title: title(for: request), name: request.title, media: media, status: request.status)
            }
            .presentationDetents([.large])
        }
        .task(id: path) { await reload() }
        .refreshable { await reload() }
    }

    @ViewBuilder private var list: some View {
        if requests.isEmpty {
            if load != nil || page == nil && failure == nil {
                LoadingRow("Loading requests…")
            } else if let empty = page?.empty, failure == nil {
                EmptyState(title: empty.title, message: empty.message, symbol: empty.symbol)
            }
        } else {
            LazyVGrid(columns: posterColumns(for: textSize), alignment: .leading, spacing: 20) {
                ForEach(requests) { request in
                    Button { selection = request } label: {
                        RequestPosterTile(request: request, card: request.card.flatMap { media.cards[$0] })
                    }
                    .buttonStyle(.plain)
                    .task(id: request.id) { await media.loadCard(for: request) }
                }
            }
            if let next {
                Button("Load more requests") { Task { await fetch(next, appending: true) } }
                    .disabled(load != nil)
            }
        }
    }

    @ViewBuilder
    private func picker(_ filter: ScreenFilter) -> some View {
        let choice = Picker(filter.label, selection: Binding(
            get: { filter.selected },
            set: { value in if let page { path = page.path(choosing: value, for: filter.name) } }
        )) {
            ForEach(filter.options, id: \.value) { Text($0.label).tag($0.value) }
        }
        .disabled(load != nil)
        if filter.isMenu { choice.pickerStyle(.menu) } else { choice.pickerStyle(.segmented) }
    }

    /// The page for this request, under whatever name and poster are known so far.
    private func title(for request: RequestsPage.Request) -> MediaTitle? {
        guard let path = request.path else { return nil }
        let card = request.card.flatMap { media.cards[$0] }
        return MediaTitle(path: path, title: card?.title ?? request.title, overview: card?.overview,
                          poster: card?.poster, badge: request.badge)
    }

    private func reload() async { await fetch(path, appending: false) }

    private func fetch(_ path: String, appending: Bool) async {
        let current = UUID()
        load = current
        failure = nil
        defer { if load == current { load = nil } }
        do {
            guard let latest = try await media.requestsPage(path), load == current else { return }
            var updated = appending ? requests : []
            var seen = Set(updated.map(\.id))
            updated.append(contentsOf: latest.requests.filter { seen.insert($0.id).inserted })
            requests = updated
            next = latest.next
            if !appending { page = latest }
        } catch {
            guard load == current else { return }
            failure = media.message(for: error)
        }
    }
}

private struct RequestPosterTile: View {
    let request: RequestsPage.Request
    let card: MediaTitle?

    private var title: String { card?.title ?? request.title }

    var body: some View {
        PosterTile(title: title, subtitle: request.subtitle) {
            MediaArtwork(path: card?.poster, aspectRatio: 2.0 / 3)
                .overlay { if let badge = request.badge { MediaCoverBadgeView(badge: badge) } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, request.badge?.label, request.subtitle].compactMap { $0 }.joined(separator: ", "))
    }
}

private struct MediaPoster: View {
    let path: String?
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        MediaArtwork(path: path, aspectRatio: width / height)
            .frame(width: width, height: height)
    }
}

private struct MediaArtwork: View {
    @Environment(\.palette) private var palette
    let path: String?
    let aspectRatio: CGFloat
    var size = "w342"
    var placeholderSymbol = "film"

    var body: some View {
        Rectangle()
            .fill(palette.surfaceRaised)
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                if let path, path.hasPrefix("/"), !path.contains(".."),
                   let url = URL(string: "/t/p/\(size)\(path)") {
                    BackendImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        placeholder
                    }
                } else {
                    placeholder
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Metrics.innerCorner))
            .accessibilityHidden(true)
    }

    private var placeholder: some View {
        Image(systemName: placeholderSymbol).foregroundStyle(palette.textTertiary)
    }
}

private struct RequestStatusRow: View {
    @Environment(\.palette) private var palette
    let status: RequestStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { badges }
                VStack(alignment: .leading, spacing: 8) { badges }
            }
            if let transfer = status.transfer {
                Text(transfer)
                    .font(Typeface.caption.monospacedDigit())
                    .foregroundStyle(palette.textSecondary)
            }
            if let progress = status.progress {
                ProgressView(value: progress)
                    .tint(palette.inProgress)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var badges: some View {
        ForEach(Array(status.badges.enumerated()), id: \.offset) { _, badge in
            ComponentPill(component: badge)
        }
    }
}

private struct MediaDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var page: TitlePage?
    @State private var order: Order?
    @State private var isRequesting = false
    @State private var isManaging = false
    @State private var message: String?
    /// Changes with every pull to refresh.
    @State private var revision = 0

    /// What the list knew about the title. It is nil while an arrival is being matched.
    let title: MediaTitle?
    let name: String
    let media: MediaStore
    var status: RequestStatus?
    var arrival: LibraryArrival?

    init(
        title: MediaTitle?, name: String? = nil, media: MediaStore, status: RequestStatus? = nil,
        arrival: LibraryArrival? = nil
    ) {
        self.title = title
        self.name = name ?? title?.title ?? ""
        self.media = media
        self.status = status
        self.arrival = arrival
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                hero
                if let trailer = page?.trailer {
                    Link(destination: trailer.url) {
                        Label(trailer.label, systemImage: trailer.symbol)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
                if let arrival { arrivalInformation(arrival) }
                if let status = page?.status ?? status { RequestStatusRow(status: status) }
                if let page { details(page) } else { overview(title?.overview) }
                if let message { Text(message).font(Typeface.caption).foregroundStyle(palette.negative) }
                if let path = page?.search { CopiesSection(path: path, revision: revision, media: media) }
                if let cast = page?.cast, !cast.isEmpty { castSection(cast) }
                if !media.isDemo, let manage = page?.manage {
                    MediaManagementSection(manage: manage, media: media, busy: $isManaging,
                                           reload: { await load() }, onRemoved: { dismiss() })
                }
            }
            .screenMargins()
            .padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .navigationTitle(page?.title ?? title?.title ?? name)
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isManaging)
        .screenBackground()
        .task(id: title?.path) { await load() }
        .refreshable {
            guard !isManaging else { return }
            revision += 1
            await load()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { dismiss() }
                    .frame(minHeight: 44)
                    .disabled(isManaging)
            }
        }
    }

    private func load() async {
        guard let path = title?.path else { return }
        do {
            guard let latest = try await media.titlePage(path) else { return }
            page = latest
            order = latest.request.map(Order.init(form:))
            message = nil
        } catch {
            message = media.message(for: error)
        }
    }

    @ViewBuilder
    private func details(_ page: TitlePage) -> some View {
        if let seasons = page.seasons { requestedSeasons(seasons) }
        if let quality = page.quality {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader("Quality")
                Text(quality).font(Typeface.body).foregroundStyle(palette.textSecondary)
            }
        }
        overview(page.overview)
        if let notice = page.notice {
            Text(notice).font(Typeface.caption).foregroundStyle(palette.textSecondary)
        }
        if let form = page.request, let order = Binding($order) {
            OrderFields(form: form, order: order)
            requestButton(form, order: order.wrappedValue)
        }
    }

    @ViewBuilder
    private func overview(_ text: String?) -> some View {
        if let text, !text.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader("Overview")
                Text(text).font(Typeface.body).foregroundStyle(palette.textSecondary)
            }
        }
    }

    private func arrivalInformation(_ arrival: LibraryArrival) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(arrival.detail.heading)
            ForEach(arrival.detail.lines, id: \.self) { line in
                Text(line).font(Typeface.body).foregroundStyle(palette.textSecondary)
            }
            Link(destination: arrival.detail.link.url) {
                Label(arrival.detail.link.label, systemImage: arrival.detail.link.symbol)
            }
            .buttonStyle(.homelabProminent)
        }
    }

    private func requestedSeasons(_ seasons: TitlePage.Seasons) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(seasons.heading)
            ForEach(seasons.rows) { season in
                HStack {
                    Text(season.title)
                    Spacer()
                    if let detail = season.detail {
                        Text(detail).foregroundStyle(palette.textSecondary)
                    }
                }
                .font(Typeface.body)
                .foregroundStyle(palette.textPrimary)
                .padding(.vertical, 4)
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let backdrop = page?.backdrop {
                MediaArtwork(path: backdrop, aspectRatio: 16.0 / 9, size: "w780")
                titleBlock
            } else if let arrival, title == nil {
                HStack(alignment: .center, spacing: 16) {
                    LibraryPoster(arrival: arrival).frame(width: 96)
                    titleBlock
                }
            } else if let poster = page?.poster ?? title?.poster {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 16) {
                        MediaPoster(path: poster, width: 96, height: 144)
                        titleBlock
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        MediaPoster(path: poster, width: 96, height: 144)
                        titleBlock
                    }
                }
            } else {
                titleBlock
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(page?.title ?? title?.title ?? name)
                .font(Typeface.screenTitle)
                .foregroundStyle(palette.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if let page {
                Text(page.summary)
                    .font(Typeface.caption)
                    .foregroundStyle(palette.textSecondary)
                if !page.genres.isEmpty {
                    Text(page.genres)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func castSection(_ cast: [TitlePage.CastMember]) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("Cast")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Array(cast.enumerated()), id: \.offset) { _, member in
                        VStack(alignment: .leading, spacing: 8) {
                            MediaArtwork(path: member.photo, aspectRatio: 1, size: "w185", placeholderSymbol: "person")
                                .frame(width: 64, height: 64)
                            Text(member.name)
                                .font(Typeface.caption.weight(.semibold))
                                .foregroundStyle(palette.textPrimary)
                            if let character = member.character, !character.isEmpty {
                                Text(character)
                                    .font(Typeface.footnote)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                        .frame(width: 112, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .fullWidthStrip()
        }
    }

    private func requestButton(_ form: OrderForm, order: Order) -> some View {
        Button {
            Task {
                isRequesting = true
                defer { isRequesting = false }
                do {
                    message = try await media.submit(order, to: form)
                    if message == nil { dismiss() }
                } catch {
                    message = media.message(for: error)
                }
            }
        } label: {
            if isRequesting { ProgressView() }
            else { Text(media.isDemo ? "Requests unavailable in demo" : form.button) }
        }
        .buttonStyle(.homelabProminent)
        .disabled(media.isDemo || isRequesting || !order.isComplete)
    }
}

/// Finds copies of a title. Only administrators get a path to it.
private struct CopiesSection: View {
    @Environment(\.palette) private var palette
    @State private var page: CopiesPage?
    @State private var failure: String?
    let path: String
    let revision: Int
    let media: MediaStore

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            if let page {
                SectionHeader(page.heading)
                if let notice = page.notice {
                    Text(notice).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                }
                if let target = page.target { CopyRowView(row: target, media: media) }
                ForEach(page.downloads, id: \.title) { download in
                    CopyRowView(row: download, media: media)
                }
                ForEach(page.seasons) { season in
                    NavigationLink { SeasonCopiesView(season: season, media: media) } label: { label(season) }
                        .buttonStyle(.plain)
                }
            } else if let failure {
                RequestFailure(message: failure) { await load() }
            } else {
                LoadingRow("Checking for copies…")
            }
        }
        .task(id: revision) { await load() }
    }

    private func label(_ season: CopiesPage.Season) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(season.title).font(Typeface.headline).foregroundStyle(palette.textPrimary)
                Text(season.detail).font(Typeface.caption).foregroundStyle(palette.textSecondary)
            }
            Spacer(minLength: 8)
            RowAccessory()
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func load() async {
        failure = nil
        do { page = try await media.copiesPage(path) ?? page }
        catch { failure = media.message(for: error) }
    }
}

private struct SeasonCopiesView: View {
    @Environment(\.palette) private var palette
    @State private var page: SeasonCopiesPage?
    @State private var failure: String?
    let season: CopiesPage.Season
    let media: MediaStore

    var body: some View {
        ScrollView {
            // Not lazy, so that a row keeps its result when it scrolls away.
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                if let failure { RequestFailure(message: failure) { await load() } }
                if let page {
                    if let notice = page.notice {
                        Text(notice).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                    }
                    if page.episodes.isEmpty {
                        EmptyState(title: page.empty.title, message: page.empty.message, symbol: page.empty.symbol)
                    } else {
                        CopyRowView(row: page.target, media: media)
                        ForEach(Array(page.episodes.enumerated()), id: \.offset) { _, episode in
                            CopyRowView(row: episode, media: media)
                        }
                    }
                } else if failure == nil {
                    LoadingRow("Loading episodes…")
                }
            }
            .screenMargins()
            .padding(.top, 8)
        }
        .navigationTitle(page?.title ?? season.title)
        .navigationBarTitleDisplayMode(.inline)
        .screenBackground()
        .task { if page == nil { await load() } }
        .refreshable { await load() }
    }

    private func load() async {
        failure = nil
        do { page = try await media.seasonPage(season.path) ?? page }
        catch { failure = media.message(for: error) }
    }
}

/// Every release on offer for one film, season or episode.
private struct ReleasesView: View {
    @Environment(\.palette) private var palette
    @State private var page: ReleasesPage?
    @State private var failure: String?
    /// Identifies the search, so that a new one doesn't inherit what the last one's rows show.
    @State private var search = UUID()
    let path: String
    let media: MediaStore

    var body: some View {
        ScrollView {
            // Not lazy, so that a row keeps its result when it scrolls away.
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let failure {
                    RequestFailure(message: failure) { search = UUID() }
                } else if let progress = page?.progress {
                    ProgressLine(progress: progress)
                } else {
                    LoadingRow("Searching…")
                }
                ForEach(Array((page?.releases ?? []).enumerated()), id: \.offset) { _, release in
                    CopyRowView(row: release, media: media)
                }
                .id(search)
            }
            .screenMargins()
            .padding(.top, 8)
        }
        .navigationTitle(page?.title ?? "Releases")
        .navigationBarTitleDisplayMode(.inline)
        .screenBackground()
        .task(id: search) { await load() }
        .refreshable { search = UUID() }
    }

    private func load() async {
        failure = nil
        page = nil
        do {
            try await media.browse(path) { page = $0 }
        } catch {
            if !Task.isCancelled { failure = media.message(for: error) }
        }
    }
}

struct ProgressLine: View {
    @Environment(\.palette) private var palette
    let progress: ScreenProgress

    var body: some View {
        HStack(spacing: 8) {
            if progress.next != nil { ProgressView() }
            Text(progress.message)
                .font(Typeface.caption)
                .foregroundStyle(palette.color(forTone: progress.tone ?? ""))
        }
    }
}

/// One thing to search for or download, and what came of it.
struct CopyRowView: View {
    @Environment(\.palette) private var palette
    @State private var progress: ScreenProgress?
    @State private var failure: String?
    @State private var isSearching = false
    @State private var confirmation = PendingConfirmation()
    let row: CopyRow
    let media: MediaStore
    /// Hears about the progress too, for a list that drops the row before the work ends.
    var onProgress: (ScreenProgress) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.title).font(Typeface.headline).foregroundStyle(palette.textPrimary)
                    if let detail = row.detail {
                        Text(detail).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                    }
                    ForEach(row.notes ?? [], id: \.self) { note in
                        Text(note).font(Typeface.caption).foregroundStyle(palette.warning)
                    }
                }
                Spacer(minLength: 8)
                if let action = row.action { button(action) }
            }
            .frame(minHeight: 44)
            if let failure {
                Text(failure).font(Typeface.caption).foregroundStyle(palette.negative)
            } else if let progress {
                ProgressLine(progress: progress)
            }
            if let browse = row.browse, let path = browse.path {
                NavigationLink {
                    ReleasesView(path: path, media: media)
                } label: {
                    Label(browse.label, systemImage: browse.symbol ?? "list.bullet")
                }
                .buttonStyle(.homelabCompact)
                .accessibilityLabel("\(browse.label), \(row.title)")
            }
        }
        .confirms($confirmation) { action in Task { await search(action) } }
    }

    private func button(_ action: ScreenAction) -> some View {
        Button {
            if action.confirm == nil { Task { await search(action) } } else { confirmation.first = action }
        } label: {
            Label(action.label, systemImage: action.symbol ?? "magnifyingglass")
        }
        .buttonStyle(.homelabCompact)
        .disabled(action.isDisabled || isSearching)
        .accessibilityLabel("\(action.label), \(row.title)")
    }

    private func search(_ action: ScreenAction) async {
        isSearching = true
        failure = nil
        progress = nil
        defer { isSearching = false }
        do {
            try await media.follow(action) {
                progress = $0
                onProgress($0)
            }
        } catch {
            failure = media.message(for: error)
        }
    }
}

/// The choices in a request form, with whatever the server offers.
private struct OrderFields: View {
    @Environment(\.palette) private var palette
    let form: OrderForm
    @Binding var order: Order

    var body: some View {
        if let seasons = form.seasons, !seasons.options.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader(seasons.heading)
                if let all = seasons.all {
                    Toggle(all, isOn: $order.everySeason)
                        .tint(palette.accent)
                        .frame(minHeight: 44)
                }
                if !order.everySeason {
                    ForEach(seasons.options) { season in
                        Toggle(season.title, isOn: Binding(
                            get: { order.seasons.contains(season.number) },
                            set: { chosen in
                                if chosen { order.seasons.insert(season.number) }
                                else { order.seasons.remove(season.number) }
                            }
                        ))
                        .tint(palette.accent)
                        .frame(minHeight: 44)
                    }
                }
            }
        }
        if !form.quality.options.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader(form.quality.heading)
                Picker(form.quality.heading, selection: $order.quality) {
                    ForEach(Array(form.quality.options.enumerated()), id: \.offset) { _, option in
                        Text(option.label).tag(option.value)
                    }
                }
                .pickerStyle(.menu)
            }
        }
    }
}

private struct MediaManagementSection: View {
    @Environment(\.palette) private var palette
    let manage: TitlePage.Management
    let media: MediaStore
    @Binding var busy: Bool
    let reload: () async -> Void
    let onRemoved: () -> Void

    @State private var confirmation = PendingConfirmation()
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(manage.heading)
            if let form = manage.edit {
                NavigationLink("Edit request") { MediaEditView(form: form, media: media, onSave: reload) }
                    .frame(minHeight: 44)
            }
            ForEach(manage.actions) { action in
                Button(action.label, role: action.isDestructive ? .destructive : nil) { confirmation.first = action }
                    .tint(action.isDestructive ? palette.negative : palette.accent)
                    .frame(minHeight: 44)
            }
            if let message {
                Text(message).font(Typeface.caption).foregroundStyle(palette.negative)
                Button("Reload management") { Task { await reload() } }
            }
            if busy { ProgressView().accessibilityLabel("Loading title management") }
        }
        .buttonStyle(.bordered)
        .disabled(busy)
        .confirms($confirmation) { action in Task { await perform(action) } }
    }

    private func perform(_ action: ScreenAction) async {
        guard !busy else { return }
        busy = true
        message = nil
        do {
            try await media.perform(action)
            onRemoved()
        } catch {
            message = media.message(for: error)
        }
        busy = false
    }
}

private struct MediaEditView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    let form: OrderForm
    let media: MediaStore
    let onSave: () async -> Void

    @State private var order: Order
    @State private var busy = false
    @State private var message: String?

    init(form: OrderForm, media: MediaStore, onSave: @escaping () async -> Void) {
        self.form = form
        self.media = media
        self.onSave = onSave
        _order = State(initialValue: Order(form: form))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                OrderFields(form: form, order: $order)
                if let message {
                    Text(message).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                }
                Button { Task { await save() } } label: {
                    if busy { ProgressView() } else { Text(form.button) }
                }
                .buttonStyle(.homelabProminent)
                .disabled(!order.isComplete)
            }
            .screenMargins()
        }
        .disabled(busy)
        .screenBackground()
        .navigationTitle(form.title)
        .navigationBarBackButtonHidden(busy)
        .interactiveDismissDisabled(busy)
    }

    private func save() async {
        guard !busy else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            message = try await media.submit(order, to: form)
            if message == nil {
                await onSave()
                dismiss()
            }
        } catch {
            message = media.message(for: error)
        }
    }
}
