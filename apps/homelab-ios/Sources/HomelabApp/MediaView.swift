import HomelabCore
import Observation
import SwiftUI
import UIKit

@Observable @MainActor
final class MediaStore {
    private let client: HomelabMedia
    let isDemo: Bool
    private let plexTokens: any TokenStoring
    private let plexCredential: PlexCredential
    private var arrivalLoad: UUID?
    private(set) var arrivals: [PlexArrival]?
    private(set) var arrivalsFailed = false
    var hasPlexAccess: Bool { plexCredential.token != nil }
    var credentialWarning: PlexCredential.Warning? { plexCredential.warning }
    private enum Access { case checking, signedOut, signedIn }
    private var access = Access.checking
    var isRestoring: Bool { access == .checking }
    var isSignedIn: Bool { access == .signedIn }
    private(set) var isLoading = false
    private(set) var results: [SeerrSearchResult] = []
    private(set) var searchFailure: String?
    let discovery: [MediaRow]
    private(set) var discoveryRows: [MediaDiscoveryFeed: [SeerrSearchResult]] = [:]
    private(set) var discoveryRowFailures: [MediaDiscoveryFeed: String] = [:]
    private(set) var genreOptions: [SeerrMediaType: [SeerrGenre]] = [:]
    private(set) var genreFailures: [SeerrMediaType: String] = [:]
    private var loadingDiscoveryRows: Set<MediaDiscoveryFeed> = []
    private var loadingGenres: Set<SeerrMediaType> = []
    private(set) var isLoadingRequests = false
    private(set) var hasLoadedRequests = false
    private(set) var requestsFailure: String?
    private(set) var requests: [SeerrRequest] = []
    private(set) var requestSummary: String?
    private(set) var requestHeadline: String?
    private(set) var requestCount: String?
    private(set) var requestSummaryRequests: [SeerrRequest]?
    private(set) var viewer: HomelabMedia.Viewer?
    private(set) var allRequests = false
    private(set) var hasMoreRequests = false
    private var requestOffset = 0
    private var requestLoad: UUID?
    private var lastSearch = ""
    private var requestDetails: [String: SeerrMediaDetails] = [:]
    private(set) var personalShelves: [RecommendationShelf] = []
    private(set) var picksRevision = 0
    private var sessionID = UUID()
    private(set) var pinGrant: PlexPINGrant?
    private(set) var failure: String?

    private let usesSeerr: Bool
    private let usesLibrary: Bool

    init(isDemo: Bool = false, manifest: BackendManifest? = nil) {
        discovery = isDemo ? DemoMediaTransport.discovery :
            manifest?.addons.first { $0.id == "seerr" }?.settings?.discovery ?? []
        usesSeerr = isDemo || manifest?.layout.tabs.values.joined().contains { $0.view.hasPrefix("seerr.") } == true
        usesLibrary = manifest?.placement("plex.recently_added") != nil
        self.isDemo = isDemo
        let preferences = UserDefaults.standard
        let identifierKey = "plex.clientIdentifier"
        let clientIdentifier = preferences.string(forKey: identifierKey) ?? UUID().uuidString
        preferences.set(clientIdentifier, forKey: identifierKey)
        #if targetEnvironment(simulator)
        plexTokens = InMemoryTokenStore()
        let tokens = InMemoryTokenStore()
        #else
        plexTokens = KeychainTokenStore(account: "plex-library")
        let tokens = KeychainTokenStore(account: "seerr-session")
        #endif
        plexCredential = PlexCredential(store: plexTokens)
        client = isDemo ? HomelabMedia(transport: DemoMediaTransport(), tokens: InMemoryTokenStore(token: "demo")) : HomelabMedia(clientIdentifier: clientIdentifier, tokens: tokens)
    }

    func restore() async {
        guard isRestoring else { return }
        let savedSession = usesSeerr ? await client.hasSession() : false
        let savedPlexToken = usesLibrary && (!usesSeerr || savedSession) && !isDemo ? await plexTokens.token() : nil
        // If the scene became inactive, the next activation can retry the check.
        guard !Task.isCancelled, isRestoring else { return }
        plexCredential.restore(savedPlexToken)
        access = (savedSession || savedPlexToken != nil) ? .signedIn : .signedOut
        if savedSession { await refreshRequests() }
    }

    func beginLogin() async -> URL? {
        failure = nil
        do {
            let grant = try await client.createGrant()
            pinGrant = grant
            return grant.authorizationURL
        } catch {
            failure = error.displayMessage
            return nil
        }
    }

    func completeLogin(using token: String) async {
        do {
            if usesSeerr { try await client.login(plexToken: token) }
            pinGrant = nil
            await plexCredential.save(token)
            access = .signedIn
            await refreshRequests()
        } catch {
            failure = error.displayMessage
            pinGrant = nil
        }
    }

    func pollPIN() async -> String? {
        guard let pinGrant else { return nil }
        do { return try await client.poll(pinGrant) }
        catch {
            failure = error.displayMessage
            self.pinGrant = nil
            return nil
        }
    }

    func search(_ query: String) async {
        let searchQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        lastSearch = searchQuery
        guard isSignedIn, !searchQuery.isEmpty else {
            isLoading = false
            results = []
            searchFailure = nil
            return
        }
        isLoading = true
        searchFailure = nil
        do {
            let matches = try await client.search(searchQuery)
            guard !Task.isCancelled, isSignedIn, lastSearch == searchQuery else { return }
            results = matches
        } catch {
            guard !Task.isCancelled, isSignedIn, lastSearch == searchQuery else { return }
            results = []
            if (error as? SeerrFailure) == .signedOut {
                handle(error)
            } else {
                let seerrFailure = error as? SeerrFailure
                searchFailure = seerrFailure?.displayMessage ?? error.localizedDescription
            }
        }
        if !Task.isCancelled { isLoading = false }
    }

    func presentation(for result: SeerrSearchResult, selected: Int?) async throws -> TitlePresentation {
        do { return try await client.presentation(for: result, selected: selected) }
        catch {
            handle(error)
            throw error
        }
    }

    func matchingResult(for arrival: PlexArrival) async -> SeerrSearchResult? {
        try? await client.match(arrival)
    }

    func refreshPicks() async {
        guard usesSeerr else { return }
        guard isSignedIn, !isDemo else { return }
        let session = sessionID
        let rows = (try? await client.personalPicks(token: plexCredential.token)) ?? []
        guard sessionID == session, isSignedIn, !Task.isCancelled else { return }
        personalShelves = rows
    }

    func refreshArrivals(onlyMissing: Bool = false) async {
        guard usesLibrary, let plexToken = plexCredential.token, isSignedIn, arrivalLoad == nil,
              !onlyMissing || arrivals == nil else { return }
        let load = UUID()
        arrivalLoad = load
        arrivalsFailed = false
        defer { if arrivalLoad == load { arrivalLoad = nil } }
        do {
            let items = try await client.recent(using: plexToken)
            guard arrivalLoad == load, !Task.isCancelled else { return }
            arrivals = items
        } catch {
            guard arrivalLoad == load, !Task.isCancelled else { return }
            arrivalsFailed = true
        }
    }

    func artwork(for arrival: PlexArrival) async -> UIImage? {
        guard isSignedIn, let data = try? await client.artwork(for: arrival),
              isSignedIn, !Task.isCancelled else { return nil }
        return UIImage(data: data)
    }

    func details(for request: SeerrRequest) async -> SeerrMediaDetails? {
        guard let media = request.media, let type = media.mediaType,
              let id = media.tmdbId, type == .movie || type == .tv else { return nil }
        let key = "\(type.rawValue)-\(id)"
        if let cached = requestDetails[key] { return cached }
        let session = sessionID
        do {
            let value = try await client.details(for: type, id: id)
            guard isSignedIn, session == sessionID, !Task.isCancelled else { return nil }
            requestDetails[key] = value
            return value
        } catch {
            return nil
        }
    }

    func cachedDetails(for request: SeerrRequest) -> SeerrMediaDetails? {
        guard let media = request.media, let type = media.mediaType,
              let id = media.tmdbId else { return nil }
        return requestDetails["\(type.rawValue)-\(id)"]
    }

    func submit(_ result: SeerrSearchResult, seasons: SeerrSeasonSelection? = nil, profileID: Int? = nil) async -> Bool {
        guard !isDemo else { return false }
        do {
            _ = try await client.request(result, seasons: seasons, profileID: profileID)
            await refreshAfterMutation()
            return true
        } catch {
            handle(error)
            return false
        }
    }

    func updateRequest(_ request: SeerrRequest, profileID: Int?, seasons: [Int]?) async throws -> SeerrRequest {
        let updated = try await client.updateRequest(request, profileID: profileID, seasons: seasons)
        await refreshAfterMutation()
        return updated
    }

    func deleteRequest(id: Int) async throws {
        try await client.deleteRequest(id: id)
        await refreshAfterMutation()
    }

    func deleteTitle(_ result: SeerrSearchResult, record: Int) async throws {
        try await client.deleteMedia(result, record: record)
        await refreshAfterMutation()
        await refreshArrivals()
    }

    func refreshAfterMutation() async {
        requestDetails = [:]
        async let requests: Void = refreshRequests(replaceInFlight: true)
        async let discovery: Void = refreshHomeDiscovery()
        if !lastSearch.isEmpty { await search(lastSearch) }
        _ = await (requests, discovery)
    }

    func discoveryPage(_ feed: MediaDiscoveryFeed, page: Int) async throws(SeerrFailure) -> SeerrDiscoveryPage {
        do throws(SeerrFailure) {
            switch feed {
            case .row(let row):
                switch row.source {
                case "popular": return try await client.popularPage(row.kind, page: page)
                case "trending": return try await client.trendingPage(row.kind, page: page)
                case "upcoming": return try await client.upcomingPage(row.kind, page: page)
                default: throw SeerrFailure.malformedResponse("Unsupported discovery source")
                }
            case .genre(let type, let genre): return try await client.genrePage(type, genreID: genre.id, page: page)
            }
        } catch {
            if error == .signedOut { handle(error) }
            throw error
        }
    }

    func refreshHomeDiscovery(onlyMissing: Bool = false) async {
        guard usesSeerr, isSignedIn else { return }
        await withTaskGroup(of: Void.self) { group in
            for row in discovery {
                group.addTask {
                    if row.source == "genres" {
                        await self.refreshGenres(row.kind, onlyMissing: onlyMissing)
                    } else {
                        await self.refreshDiscoveryRow(.row(row), onlyMissing: onlyMissing)
                    }
                }
            }
        }
    }

    func refreshDiscoveryRow(_ feed: MediaDiscoveryFeed, onlyMissing: Bool = false) async {
        if onlyMissing, discoveryRows[feed] != nil { return }
        guard isSignedIn, loadingDiscoveryRows.insert(feed).inserted else { return }
        let session = sessionID
        defer { loadingDiscoveryRows.remove(feed) }
        discoveryRowFailures[feed] = nil
        do {
            let page = try await discoveryPage(feed, page: 1)
            guard isSignedIn, session == sessionID, !Task.isCancelled else { return }
            discoveryRows[feed] = page.results
        } catch {
            guard isSignedIn, session == sessionID, !Task.isCancelled else { return }
            if (error as? SeerrFailure) == .signedOut { handle(error) }
            else { discoveryRowFailures[feed] = error.displayMessage }
        }
    }

    func refreshGenres(_ type: SeerrMediaType, onlyMissing: Bool = false) async {
        if onlyMissing, genreOptions[type] != nil { return }
        guard isSignedIn, loadingGenres.insert(type).inserted else { return }
        let session = sessionID
        defer { loadingGenres.remove(type) }
        genreFailures[type] = nil
        do {
            let genres = try await client.genres(type)
            guard isSignedIn, session == sessionID, !Task.isCancelled else { return }
            genreOptions[type] = genres
        } catch {
            guard isSignedIn, session == sessionID, !Task.isCancelled else { return }
            if (error as? SeerrFailure) == .signedOut { handle(error) }
            else { genreFailures[type] = error.displayMessage }
        }
    }

    func refreshRequests(
        all: Bool? = nil,
        status: SeerrRequestStatusFilter = .all,
        mediaType: SeerrMediaTypeFilter = .all,
        append: Bool = false,
        replaceInFlight: Bool = false
    ) async {
        guard usesSeerr else { return }
        guard isSignedIn, replaceInFlight || !isLoadingRequests else { return }
        let load = UUID()
        requestLoad = load
        let session = sessionID
        let scope = all ?? allRequests
        let offset = append ? requestOffset : 0
        var updatedRequests = append ? requests : []
        var knownIDs = Set(updatedRequests.map(\.id))
        isLoadingRequests = true
        if !append {
            requests = []
            hasLoadedRequests = false
            hasMoreRequests = false
            requestOffset = 0
        }
        defer {
            if requestLoad == load {
                requestLoad = nil
                isLoadingRequests = false
            }
        }
        requestsFailure = nil
        do {
            let page = try await client.requestPage(
                all: scope, offset: offset, status: status, mediaType: mediaType
            )
            guard isSignedIn, session == sessionID, requestLoad == load, !Task.isCancelled else { return }
            updatedRequests.append(contentsOf: page.results.filter { knownIDs.insert($0.id).inserted })
            viewer = page.viewer
            allRequests = scope
            requests = updatedRequests
            requestOffset = page.nextOffset
            hasMoreRequests = page.hasMore
            if !scope && status == .all && mediaType == .all {
                if offset == 0 {
                    requestSummary = page.breakdown
                    requestHeadline = page.headline
                }
                requestCount = page.countLabel(loaded: updatedRequests.count)
                requestSummaryRequests = updatedRequests
                picksRevision += 1
            }
            hasLoadedRequests = true
        } catch {
            guard isSignedIn, session == sessionID, requestLoad == load, !Task.isCancelled else { return }
            if (error as? SeerrFailure) == .signedOut { handle(error) }
            else { requestsFailure = mediaManagementMessage(error) }
        }
    }

    func signOut() async {
        failure = nil
        do {
            if usesSeerr { try await client.signOut() }
            clearSessionContent()
            await plexCredential.clear()
        } catch {
            handle(error)
        }
    }

    func retryPlexTokenRemoval() async {
        await plexCredential.retryClear()
    }

    private func handle(_ error: Error) {
        let seerrFailure = error as? SeerrFailure
        failure = seerrFailure?.displayMessage ?? error.localizedDescription
        if seerrFailure == .signedOut { clearSessionContent() }
    }

    private func clearSessionContent() {
        access = .signedOut
        isLoading = false
        discoveryRows = [:]
        discoveryRowFailures = [:]
        loadingDiscoveryRows.removeAll()
        genreOptions = [:]
        genreFailures = [:]
        loadingGenres.removeAll()
        requestsFailure = nil
        hasLoadedRequests = false
        searchFailure = nil
        requests = []
        personalShelves = []
        requestSummary = nil
        requestHeadline = nil
        requestCount = nil
        requestSummaryRequests = nil
        viewer = nil
        allRequests = false
        hasMoreRequests = false
        requestOffset = 0
        requestLoad = nil
        isLoadingRequests = false
        lastSearch = ""
        results = []
        requestDetails = [:]
        sessionID = UUID()
        plexCredential.restore(nil)
        arrivals = nil
        arrivalsFailed = false
        arrivalLoad = nil
    }
}

struct MediaView: View {
    @Environment(Session.self) private var session
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.openURL) private var openURL
    @State private var query = ""
    @FocusState private var searchIsFocused: Bool
    @State private var searchMediaType: SeerrMediaTypeFilter = .all
    @State private var selection: SeerrSearchResult?
    @State private var isShowingProfile = false
    @State private var arrivalSelection: PlexArrival?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if media.credentialWarning == .saveFailed {
                    Text("Plex access may need sign-in again after restarting because the credential could not be saved.")
                        .font(Typeface.footnote)
                        .foregroundStyle(palette.negative)
                }
                if media.isSignedIn && session.displays("seerr.discovery") { searchField }
                if !media.isDemo && session.displays("qbittorrent.downloads") && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    NavigationLink { DownloadsView() } label: {
                        DashboardLinkLabel(title: "Downloads", detail: "Manage qBittorrent", symbol: "arrow.down.circle")
                    }
                    .buttonStyle(.plain)
                }
                if media.isRestoring {
                    ProgressView("Restoring media session…")
                } else if media.isSignedIn {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if session.displays("plex.recently_added"), media.hasPlexAccess { arrivalsSection }
                        if session.displays("seerr.discovery") {
                            ForEach(media.personalShelves) { shelf in
                                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                                    SectionHeader(shelf.title)
                                    posterStrip(shelf.titles)
                                }
                            }
                            ForEach(media.discovery) { row in
                                if row.source == "genres" {
                                    genreSection(row.kind, title: row.title)
                                } else {
                                    discoverySection(row.title, feed: .row(row))
                                }
                            }
                        }
                        if session.displays("seerr.requests") { requestsLink }
                    } else if let failure = media.searchFailure {
                        RequestFailure(message: failure) { await media.search(query) }
                    } else {
                        searchSection
                    }
                } else if session.displays("seerr.discovery") || session.displays("seerr.requests") || session.displays("plex.recently_added") {
                    signInCard
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 28)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .toolbar(.hidden, for: .navigationBar)
        .screenBackground()
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(
                title: "Media",
                profileAction: { isShowingProfile = true }
            )
            .padding(.horizontal, Metrics.gutter)
            .padding(.top, 2)
            .padding(.bottom, 8)
            .background(palette.canvas)
        }
        .task(id: SearchTask(query: query, isSignedIn: media.isSignedIn)) {
            guard media.isSignedIn else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            await media.search(query)
        }
        .task(id: media.pinGrant?.id) {
            guard let grant = media.pinGrant else { return }
            while !Task.isCancelled && Date() < grant.expiresAt {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                if let token = await media.pollPIN() {
                    await media.completeLogin(using: token)
                    return
                }
            }
        }
        .task(id: media.isSignedIn) {
            await media.refreshHomeDiscovery(onlyMissing: true)
        }
        .task(id: [media.picksRevision, media.hasPlexAccess ? 1 : 0]) {
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            if session.displays("seerr.discovery") { await media.refreshPicks() }
        }
        .task(id: media.hasPlexAccess) { await media.refreshArrivals(onlyMissing: true) }
        .refreshable {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                async let requests: Void = media.refreshRequests(all: false)
                async let arrivals: Void = media.refreshArrivals()
                async let discovery: Void = media.refreshHomeDiscovery()
                _ = await (arrivals, requests)
                await discovery
            } else {
                await media.search(query)
            }
        }
        .sheet(item: $arrivalSelection) { arrival in
            NavigationStack { MediaArrivalDetailView(arrival: arrival, media: media) }
                .presentationDetents([.large])
        }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
        .sheet(item: $selection) { result in
            NavigationStack {
                MediaDetailView(result: result, media: media)
            }
            .presentationDetents([.large])
        }
    }

    private struct SearchTask: Equatable {
        let query: String
        let isSignedIn: Bool
    }

    private var signInCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                Label("Seerr", systemImage: "play.rectangle.on.rectangle")
                    .font(Typeface.headline)
                    .foregroundStyle(palette.textPrimary)
                Text("Sign in with Plex to search your library and request movies or TV.")
                    .font(Typeface.caption)
                    .foregroundStyle(palette.textSecondary)
                if let grant = media.pinGrant {
                    Text("Waiting for Plex authorization")
                        .font(Typeface.caption.weight(.semibold))
                        .foregroundStyle(palette.textPrimary)
                    Link(destination: grant.authorizationURL) {
                        Label("Open Plex", systemImage: "arrow.up.right")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        Task {
                            if let url = await media.beginLogin() { openURL(url) }
                        }
                    } label: {
                        Label("Continue with Plex", systemImage: "person.badge.key")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                }
                if let failure = media.failure {
                    Text(failure).font(Typeface.footnote).foregroundStyle(palette.negative)
                }
            }
        }
        .padding(.top, 16)
    }

    private var searchSection: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            Picker("Media type", selection: $searchMediaType) {
                ForEach(SeerrMediaTypeFilter.allCases, id: \.self) { type in
                    Text(type.label).tag(type)
                }
            }
            .pickerStyle(.segmented)
            if media.isLoading {
                ProgressView("Searching Seerr…")
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                let results = media.results.filter { result in
                    searchMediaType == .all || result.mediaType.rawValue == searchMediaType.rawValue
                }
                if results.isEmpty, media.searchFailure == nil {
                    EmptyState(title: "No \(searchMediaType == .all ? "titles" : searchMediaType.label.lowercased()) found", message: "Try another movie or TV title.")
                }
                if !results.isEmpty {
                    LazyVGrid(columns: posterColumns(for: textSize), alignment: .leading, spacing: 20) {
                        ForEach(results, id: \.stableID) { result in
                            Button { selection = result } label: {
                                MediaPosterTile(result: result)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(palette.textTertiary)
            TextField("Search movies and TV", text: $query)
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
        .padding(.horizontal, 13)
        .frame(minHeight: 48)
        .background(palette.surfaceRaised, in: Capsule())
        .accessibilityElement(children: .contain)
    }

    private var requestsLink: some View {
        NavigationLink(value: MediaDestination.requests) {
            Card {
                HStack(spacing: 12) {
                    Image(systemName: "list.bullet")
                        .font(Typeface.headline)
                        .foregroundStyle(palette.accent)
                        .frame(width: 36, height: 36)
                        .background(palette.accentMuted, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your requests")
                            .font(Typeface.headline)
                            .foregroundStyle(palette.textPrimary)
                        if let summary = media.requestSummary, !summary.isEmpty {
                            Text(summary)
                                .font(Typeface.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(Typeface.footnote.weight(.semibold))
                        .foregroundStyle(palette.textTertiary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
    }

    private var arrivalsSection: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("What’s New") {
                if media.arrivals?.isEmpty == false {
                    NavigationLink(value: MediaDestination.arrivals) {
                        Text("See All")
                            .font(Typeface.caption.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("See all recent additions")
                }
            }
            if media.arrivalsFailed {
                RequestFailure(message: "Could not load recent additions from Plex.") {
                    await media.refreshArrivals()
                }
            }
            if let arrivals = media.arrivals {
                if arrivals.isEmpty {
                    Text("No recent additions.")
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(arrivals.prefix(session.options("plex.recently_added")?.limit ?? Int.max)) { arrival in
                                Button { arrivalSelection = arrival } label: {
                                    PosterTile(title: arrival.item.grandparentTitle ?? arrival.item.title,
                                               subtitle: arrival.episodeNumber) {
                                        PlexPoster(arrival: arrival)
                                    }
                                    .frame(width: 112)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
            } else if !media.arrivalsFailed {
                ProgressView("Loading recent additions…")
            }
        }
    }

    private func discoverySection(_ title: String, feed: MediaDiscoveryFeed) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(title) {
                let titles = discoveryTitles(for: feed)
                if titles?.isEmpty == false {
                    NavigationLink(value: MediaDestination.discovery(feed)) {
                        Text("See All")
                            .font(Typeface.caption.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("See all \(title.lowercased())")
                }
            }
            let failure = discoveryFailure(for: feed)
            if let failure {
                RequestFailure(message: failure) {
                    await media.refreshDiscoveryRow(feed)
                }
            }
            if let titles = discoveryTitles(for: feed) {
                if titles.isEmpty {
                    Text("No suggestions available.")
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                } else {
                    posterStrip(titles)
                }
            } else if failure == nil {
                ProgressView("Loading suggestions…")
            }
        }
    }

    private func posterStrip(_ titles: [SeerrSearchResult]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(titles.prefix(session.options("seerr.discovery")?.limit ?? Int.max), id: \.stableID) { result in
                    Button { selection = result } label: {
                        MediaPosterTile(result: result)
                            .frame(width: 112)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func discoveryTitles(for feed: MediaDiscoveryFeed) -> [SeerrSearchResult]? {
        return media.discoveryRows[feed]
    }

    private func discoveryFailure(for feed: MediaDiscoveryFeed) -> String? {
        return media.discoveryRowFailures[feed]
    }

    private func genreSection(_ type: SeerrMediaType, title: String) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(title) {
                if media.genreOptions[type]?.isEmpty == false {
                    NavigationLink(value: MediaDestination.genres(type)) {
                        Text("See All")
                            .font(Typeface.caption.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("See all \(type == .movie ? "movie" : "TV") genres")
                }
            }
            if let failure = media.genreFailures[type] {
                RequestFailure(message: failure) { await media.refreshGenres(type) }
            }
            if let genres = media.genreOptions[type] {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(genres) { genre in
                            NavigationLink(value: MediaDestination.discovery(.genre(type, genre))) {
                                GenreTile(genre: genre)
                                    .frame(width: 150)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            } else if media.genreFailures[type] == nil {
                ProgressView("Loading genres…")
            }
        }
    }
}

private struct GenreTile: View {
    @Environment(\.palette) private var palette
    let genre: SeerrGenre

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MediaArtwork(path: genre.backdrops.first, aspectRatio: 16.0 / 9, size: "w342")
            Text(genre.name)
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
    let type: SeerrMediaType

    private var columns: [GridItem] { posterColumns(for: textSize) }

    var body: some View {
        ScrollView {
            if let genres = media.genreOptions[type], !genres.isEmpty {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    ForEach(genres) { genre in
                        NavigationLink(value: MediaDestination.discovery(.genre(type, genre))) {
                            GenreTile(genre: genre)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, 28)
            } else if let failure = media.genreFailures[type] {
                RequestFailure(message: failure) { await media.refreshGenres(type) }
                    .padding(.horizontal, Metrics.gutter)
            } else {
                ProgressView("Loading genres…")
                    .task { await media.refreshGenres(type) }
            }
        }
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(title: type == .movie ? "Movie genres" : "TV genres", backTitle: "Media", onBack: { dismiss() })
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, 8)
        }
    }
}

struct MediaArrivalsView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var selection: PlexArrival?

    private var columns: [GridItem] { posterColumns(for: textSize) }

    var body: some View {
        ScrollView {
            if let arrivals = media.arrivals, !arrivals.isEmpty {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                    ForEach(arrivals) { arrival in
                        Button { selection = arrival } label: {
                            PosterTile(title: arrival.item.grandparentTitle ?? arrival.item.title,
                                       subtitle: arrival.episodeNumber) {
                                PlexPoster(arrival: arrival)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, 28)
            } else if media.arrivalsFailed {
                RequestFailure(message: "Could not load recent additions from Plex.") {
                    await media.refreshArrivals()
                }
                .padding(.horizontal, Metrics.gutter)
            } else {
                ProgressView("Loading recent additions…")
                    .task { await media.refreshArrivals() }
            }
        }
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(title: "What’s New", backTitle: "Media", onBack: { dismiss() })
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, 8)
        }
        .sheet(item: $selection) { arrival in
            NavigationStack { MediaArrivalDetailView(arrival: arrival, media: media) }
                .presentationDetents([.large])
        }
    }
}

struct MediaDiscoveryView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize

    let feed: MediaDiscoveryFeed
    @State private var results: [SeerrSearchResult]?
    @State private var nextPage = 1
    @State private var lastPage: Int?
    @State private var failedPage: Int?
    @State private var failure: String?
    @State private var isLoading = false
    @State private var selection: SeerrSearchResult?

    private var columns: [GridItem] {
        posterColumns(for: textSize)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if media.isRestoring {
                    ProgressView("Restoring media session…")
                } else if !media.isSignedIn {
                    EmptyState(title: "Seerr is disconnected", message: "Return to Media to sign in with Plex.")
                } else {
                    let titles = results ?? discoveryTitles
                    if !titles.isEmpty {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                            ForEach(titles) { result in
                                Button { selection = result } label: {
                                    MediaPosterTile(result: result)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else if results != nil, failure == nil {
                        EmptyState(title: "No titles found", message: "Pull down to refresh Seerr.")
                    }

                    if let failure, let failedPage {
                        RequestFailure(message: failure) { await load(page: failedPage) }
                    } else if isLoading {
                        ProgressView("Loading titles…")
                    } else if let lastPage, nextPage <= lastPage {
                        Button("Load more") { Task { await load(page: nextPage) } }
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 28)
        }
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            ScreenHeader(title: feed.title, backTitle: "Media", onBack: { dismiss() })
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, 8)
                .background(palette.canvas)
        }
        .task(id: media.isSignedIn) { if results == nil { await load(page: 1) } }
        .refreshable { await load(page: 1) }
        .sheet(item: $selection) { result in
            NavigationStack { MediaDetailView(result: result, media: media) }
                .presentationDetents([.large])
        }
    }

    private func load(page: Int) async {
        guard media.isSignedIn, !isLoading else { return }
        isLoading = true
        failure = nil
        failedPage = nil
        defer { isLoading = false }
        do {
            let response = try await media.discoveryPage(feed, page: page)
            guard !Task.isCancelled, media.isSignedIn else { return }
            var updated = page == 1 ? [] : (results ?? [])
            var seen = Set(updated.map(\.id))
            updated.append(contentsOf: response.results.filter { seen.insert($0.id).inserted })
            results = updated
            nextPage = page + 1
            if response.results.isEmpty {
                lastPage = page
            } else if let totalPages = response.totalPages {
                lastPage = totalPages
            } else if page == 1 {
                lastPage = nil
            }
        } catch {
            guard !Task.isCancelled, media.isSignedIn else { return }
            failure = error.displayMessage
            failedPage = page
        }
    }

    private var discoveryTitles: [SeerrSearchResult] {
        return media.discoveryRows[feed] ?? []
    }
}

private struct MediaPosterTile: View {
    @Environment(\.palette) private var palette
    let result: SeerrSearchResult

    var body: some View {
        PosterTile(title: result.title) {
            MediaArtwork(path: result.posterPath, aspectRatio: 2.0 / 3)
                .overlay {
                    if let badge = result.badge {
                        MediaCoverBadgeView(badge: badge)
                    }
                }
        }
        .accessibilityLabel(result.title)
    }
}

private struct MediaCoverBadgeView: View {
    @Environment(\.palette) private var palette
    let badge: AddonComponent

    var body: some View {
        Color.clear
            .overlay(alignment: .topTrailing) {
                Image(systemName: badge.symbol)
                    .font(.caption.bold())
                    .foregroundStyle(palette.canvas)
                    .frame(width: 30, height: 30)
                    .background(badge.tint(palette), in: Circle())
                    .padding(6)
            }
            .overlay(alignment: .bottomLeading) {
                Text(badge.label)
                    .font(.caption2.bold())
                    .foregroundStyle(palette.canvas)
                    .lineLimit(1)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(badge.tint(palette), in: Capsule())
                    .padding(6)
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

private extension PlexArrival {
    var episodeNumber: String? {
        guard let season = item.parentIndex, let episode = item.index,
              item.grandparentTitle != nil else { return nil }
        return String(format: "S%02dE%02d", season, episode)
    }
}

private struct PlexPoster: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @State private var image: UIImage?
    let arrival: PlexArrival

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
    let arrival: PlexArrival
    let media: MediaStore
    @State private var result: SeerrSearchResult?

    private var fallbackResult: SeerrSearchResult {
        SeerrSearchResult(
            id: -1,
            mediaType: arrival.item.grandparentTitle == nil ? .movie : .tv,
            title: arrival.item.grandparentTitle ?? arrival.item.title
        )
    }

    var body: some View {
        MediaDetailView(result: result ?? fallbackResult, media: media, arrival: arrival)
            .task(id: arrival.id) {
                result = await media.matchingResult(for: arrival)
            }
    }
}

private func posterColumns(for textSize: DynamicTypeSize) -> [GridItem] {
    textSize.isAccessibilitySize
        ? [GridItem(.flexible())]
        : [GridItem(.adaptive(minimum: 100, maximum: 170), spacing: 12)]
}

struct MediaRequestsView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var selection: SeerrRequest?
    @State private var statusFilter: SeerrRequestStatusFilter = .all
    @State private var mediaTypeFilter: SeerrMediaTypeFilter = .all

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                if media.isRestoring {
                    ProgressView("Restoring media session…")
                } else if !media.isSignedIn {
                    EmptyState(title: "Seerr is disconnected", message: "Return to Media to sign in with Plex.")
                } else {
                    if media.viewer?.canManageRequests == true {
                        Picker("Requests", selection: Binding(
                            get: { media.allRequests },
                            set: { all in
                                Task {
                                    await media.refreshRequests(
                                        all: all, status: statusFilter, mediaType: mediaTypeFilter,
                                        replaceInFlight: true
                                    )
                                }
                            }
                        )) {
                            Text("Yours").tag(false)
                            Text("All").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .disabled(media.isLoadingRequests)
                    }
                    Picker("Media type", selection: Binding(
                        get: { mediaTypeFilter },
                        set: { filter in
                            mediaTypeFilter = filter
                            Task { await reloadRequests() }
                        }
                    )) {
                        ForEach(SeerrMediaTypeFilter.allCases, id: \.self) { type in
                            Text(type.label).tag(type)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(media.isLoadingRequests)
                    Picker("Status", selection: Binding(
                        get: { statusFilter },
                        set: { filter in
                            statusFilter = filter
                            Task { await reloadRequests() }
                        }
                    )) {
                        ForEach(SeerrRequestStatusFilter.allCases, id: \.self) { filter in
                            Text(filter.label).tag(filter)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(media.isLoadingRequests)
                    if let failure = media.requestsFailure {
                        RequestFailure(message: failure) { await reloadRequests() }
                    }
                    if media.isLoadingRequests && media.requests.isEmpty {
                        ProgressView("Loading requests…")
                    } else if media.requests.isEmpty {
                        if media.requestsFailure == nil {
                            if media.hasLoadedRequests {
                                let isFiltered = statusFilter != .all || mediaTypeFilter != .all
                                EmptyState(
                                    title: isFiltered ? "No matching requests" : "No requests yet",
                                    message: isFiltered ? "Try a different status or media type." : "Titles you request will appear here."
                                )
                            } else {
                                ProgressView("Loading requests…")
                            }
                        }
                    } else {
                        LazyVGrid(columns: posterColumns(for: textSize), alignment: .leading, spacing: 16) {
                            ForEach(media.requests) { request in
                                Button { selection = request } label: {
                                    RequestPosterTile(request: request, details: media.cachedDetails(for: request))
                                }
                                .buttonStyle(.plain)
                                .task(id: request.id) { _ = await media.details(for: request) }
                            }
                        }
                        if media.hasMoreRequests {
                            Button("Load more requests") {
                                Task {
                                    await media.refreshRequests(
                                        all: media.allRequests, status: statusFilter,
                                        mediaType: mediaTypeFilter, append: true
                                    )
                                }
                            }
                                .disabled(media.isLoadingRequests)
                        }
                    }
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 28)
        }
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 12) {
                ScreenHeader(title: media.allRequests ? "All requests" : "Your requests", backTitle: "Media", onBack: { dismiss() })
                if media.isSignedIn {
                    Button {
                        Task { await reloadRequests() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Refresh requests")
                    .disabled(media.isLoadingRequests)
                }
            }
            .padding(.horizontal, Metrics.gutter)
            .padding(.bottom, 8)
            .background(palette.canvas)
        }
        .sheet(item: $selection) { request in
            NavigationStack { RequestDetailDestination(request: request) }
                .presentationDetents([.large])
        }
        .task { await reloadRequests() }
        .refreshable { await reloadRequests() }
    }

    private func reloadRequests() async {
        await media.refreshRequests(
            all: media.allRequests, status: statusFilter, mediaType: mediaTypeFilter,
            replaceInFlight: true
        )
    }
}

private struct RequestDetailDestination: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.dismiss) private var dismiss
    let request: SeerrRequest

    var body: some View {
        if let id = request.media?.tmdbId, let type = request.media?.mediaType ?? request.type,
           type == .movie || type == .tv {
            let details = media.cachedDetails(for: request)
            MediaDetailView(
                result: SeerrSearchResult(id: id, mediaType: type,
                    title: details?.title ?? request.media?.displayTitle ?? "Media request",
                    overview: details?.overview, posterPath: details?.posterPath,
                    releaseDate: details?.releaseDate),
                media: media, request: request
            )
        } else {
            VStack {
                EmptyState(title: "Title details unavailable", message: "Seerr did not return a movie or TV title.")
                RequestStatusRow(request: request)
            }
            .padding(Metrics.gutter)
            .screenBackground()
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
    }
}

private struct RequestPosterTile: View {
    @Environment(\.palette) private var palette
    let request: SeerrRequest
    let details: SeerrMediaDetails?

    private var title: String { details?.title ?? request.media?.displayTitle ?? "Media request" }

    var body: some View {
        let subtitle = request.subtitle
        PosterTile(title: title, subtitle: subtitle) {
            MediaArtwork(path: details?.posterPath, aspectRatio: 2.0 / 3)
                .overlay { if let badge = request.badge { MediaCoverBadgeView(badge: badge) } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, request.badge?.label, subtitle].compactMap { $0 }.joined(separator: ", "))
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
    let request: SeerrRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { badges }
                VStack(alignment: .leading, spacing: 6) { badges }
            }
            if let transfer = request.transfer {
                Text(transfer.label)
                    .font(Typeface.caption.monospacedDigit())
                    .foregroundStyle(palette.textSecondary)
                if let fraction = transfer.fraction {
                    ProgressView(value: fraction)
                        .tint(palette.inProgress)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    @ViewBuilder private var badges: some View {
        ForEach(Array((request.badges ?? []).enumerated()), id: \.offset) { _, badge in
            ComponentPill(component: badge)
        }
    }
}

private struct MediaDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var presentation: TitlePresentation?
    private var details: SeerrMediaDetails? { presentation?.details }
    @State private var selectedSeasons: Set<Int> = []
    @State private var allSeasons = true
    private var qualityProfiles: [HomelabMedia.QualityProfile] { presentation?.profiles ?? [] }
    @State private var selectedProfileID: Int?
    @State private var isRequesting = false
    @State private var message: String?
    @State private var isManaging = false

    let result: SeerrSearchResult
    let media: MediaStore
    var request: SeerrRequest? = nil
    var arrival: PlexArrival? = nil

    @State private var requestRefreshFailed = false
    private var displayedRequest: SeerrRequest? { presentation?.current ?? request }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                hero
                if let trailer = details?.trailerURL {
                    Link(destination: trailer) {
                        Label("Watch trailer", systemImage: "play.fill")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Opens YouTube")
                }
                if let arrival { arrivalInformation(arrival) }
                if let displayedRequest {
                    RequestStatusRow(request: displayedRequest)
                    if requestRefreshFailed {
                        Text("Showing the last request reading. Pull to retry.")
                            .font(Typeface.caption)
                            .foregroundStyle(palette.warning)
                    }
                }
                if let presentation, !presentation.requested.isEmpty {
                    requestedSeasonSummary(presentation)
                }
                if let presentation, presentation.current != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader("Quality")
                        Text(presentation.quality).font(Typeface.body).foregroundStyle(palette.textSecondary)
                    }
                }
                if let overview = details?.overview ?? result.overview, !overview.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader("Overview")
                        Text(overview).font(Typeface.body).foregroundStyle(palette.textSecondary)
                    }
                }
                if let presentation {
                    if !presentation.remaining.isEmpty {
                        seasonPicker(presentation.remaining, title: presentation.more ? presentation.requestLabel ?? "" : "Seasons",
                                     allowsAll: !presentation.more)
                    }
                    if let notice = presentation.notice {
                        Text(notice).font(Typeface.caption).foregroundStyle(palette.textSecondary)
                    }
                    if presentation.current == nil, !qualityProfiles.isEmpty { qualityProfilePicker }
                    if let label = presentation.requestLabel { requestButton(presentation, label: label) }
                }
                if let message { Text(message).font(Typeface.caption).foregroundStyle(palette.negative) }
                if let cast = details?.cast, !cast.isEmpty {
                    castSection(cast)
                }
                if !media.isDemo, let presentation,
                   presentation.edit || presentation.deleteRequest || presentation.deleteTitle != nil {
                    MediaManagementSection(result: result, presentation: presentation, media: media,
                                           busy: $isManaging, reload: { await loadDetails() }) {
                        dismiss()
                    }
                }
            }
            .padding(Metrics.gutter)
        }
        .navigationTitle(result.title)
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isManaging)
        .screenBackground()
        .task(id: result.id) { await loadDetails() }
        .refreshable {
            if !isManaging { await loadDetails() }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { dismiss() }
                    .frame(minHeight: 44)
                    .disabled(isManaging)
            }
        }
    }

    private func loadDetails() async {
        guard result.id > 0 else { return }
        do {
            let updated = try await media.presentation(for: result, selected: request?.id)
            guard !Task.isCancelled else { return }
            presentation = updated
            selectedSeasons.formIntersection(updated.remaining.map(\.seasonNumber))
            selectedProfileID = nil
            requestRefreshFailed = false
            message = nil
        } catch {
            guard !Task.isCancelled else { return }
            requestRefreshFailed = displayedRequest != nil
            message = mediaManagementMessage(error)
        }
    }

    @ViewBuilder
    private func arrivalInformation(_ arrival: PlexArrival) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("In your library")
            if let series = arrival.item.grandparentTitle {
                Text([series, arrival.episodeNumber].compactMap { $0 }.joined(separator: " · "))
                    .font(Typeface.body)
                    .foregroundStyle(palette.textSecondary)
            }
            if let summary = arrival.item.summary, !summary.isEmpty {
                Text(summary).font(Typeface.body).foregroundStyle(palette.textSecondary)
            }
            if let url = arrival.webURL {
                Link(destination: url) {
                    Label("Open in Plex", systemImage: "arrow.up.right")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func requestedSeasonSummary(_ presentation: TitlePresentation) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(presentation.seasonHeading)
                ForEach(presentation.requested) { season in
                    let number = season.seasonNumber
                    HStack {
                        Text(number == 0 ? "Specials" : season.name ?? "Season \(number)")
                        Spacer()
                        if let count = season.episodeCount {
                            Text("\(count) episodes")
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    .font(Typeface.body)
                    .foregroundStyle(palette.textPrimary)
                    .padding(.vertical, 3)
                }
            }
    }

    private var qualityProfilePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Quality")
            Picker("Quality profile", selection: $selectedProfileID) {
                Text(defaultProfileLabel).tag(Int?.none)
                ForEach(qualityProfiles) { profile in
                    Text(profile.name).tag(Optional(profile.id))
                }
            }
            .pickerStyle(.menu)
        }
    }

    private var defaultProfileLabel: String { presentation?.defaultLabel ?? "" }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let backdrop = details?.backdropPath {
                MediaArtwork(path: backdrop, aspectRatio: 16.0 / 9, size: "w780")
                titleBlock
            } else if let arrival, result.id <= 0 {
                HStack(alignment: .center, spacing: 16) {
                    PlexPoster(arrival: arrival).frame(width: 96)
                    titleBlock
                }
            } else if let poster = details?.posterPath ?? result.posterPath {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 16) {
                        MediaPoster(path: poster, width: 96, height: 144)
                        titleBlock
                    }
                    VStack(alignment: .leading, spacing: 14) {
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
        VStack(alignment: .leading, spacing: 7) {
            Text(details?.title ?? result.title)
                .font(.largeTitle.bold())
                .foregroundStyle(palette.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(summaryLine)
                .font(Typeface.caption)
                .foregroundStyle(palette.textSecondary)
            if let genres = details?.genres, !genres.isEmpty {
                Text(genres.joined(separator: " · "))
                    .font(Typeface.caption)
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var summaryLine: String { presentation?.summary ?? "" }

    private func castSection(_ cast: [SeerrCastMember]) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("Cast")
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(Array(cast.enumerated()), id: \.offset) { _, member in
                        VStack(alignment: .leading, spacing: 6) {
                            MediaArtwork(path: member.profilePath, aspectRatio: 1, size: "w185", placeholderSymbol: "person")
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
        }
    }

    private func seasonPicker(_ seasons: [SeerrSeason], title: String = "Seasons", allowsAll: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title)
            if allowsAll {
                Toggle("All seasons", isOn: $allSeasons)
                    .tint(palette.accent)
                    .frame(minHeight: 44)
            }
            if !allowsAll || !allSeasons {
                ForEach(seasons) { season in
                    Toggle(season.name ?? "Season \(season.seasonNumber)", isOn: Binding(
                        get: { selectedSeasons.contains(season.seasonNumber) },
                        set: { isSelected in
                            if isSelected { selectedSeasons.insert(season.seasonNumber) }
                            else { selectedSeasons.remove(season.seasonNumber) }
                        }
                    ))
                    .frame(minHeight: 44)
                }
            }
        }
    }

    private func requestButton(_ presentation: TitlePresentation, label: String) -> some View {
        let isRequestingMore = presentation.more
        return Button {
            Task {
                isRequesting = true
                let seasons: SeerrSeasonSelection? = if result.mediaType == .tv {
                    isRequestingMore ? .selected(selectedSeasons.sorted())
                        : (allSeasons ? .all : .selected(selectedSeasons.sorted()))
                } else { nil }
                let profileID = presentation.requestProfile ?? selectedProfileID
                if await media.submit(result, seasons: seasons, profileID: profileID) {
                    dismiss()
                } else {
                    message = media.failure ?? "The request could not be sent. Try again."
                }
                isRequesting = false
            }
        } label: {
            Group {
                if isRequesting { ProgressView().frame(maxWidth: .infinity, minHeight: 50) }
                else {
                    Text(media.isDemo ? "Requests unavailable in demo" : label)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(media.isDemo || isRequesting || (isRequestingMore
            ? selectedSeasons.isEmpty
            : (result.mediaType == .tv && !allSeasons && selectedSeasons.isEmpty)))
    }
}

private struct MediaManagementSection: View {
    @Environment(\.palette) private var palette
    let result: SeerrSearchResult
    let presentation: TitlePresentation
    let media: MediaStore
    @Binding var busy: Bool
    let reload: () async -> Void
    let onRequestRemoved: () -> Void

    @State private var operation: Removal?
    @State private var message: String?

    private enum Removal {
        case request(Int)
        case title(Int)

        var label: String {
            switch self {
            case .request: "Delete Request"
            case .title: "Delete Title and Files"
            }
        }

        func explanation(title: String) -> String {
            switch self {
            case .request: "Delete the selected request for \(title) from Seerr."
            case .title:
                "Delete \(title), its downloaded files, its Seerr record, and all requests for it."
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("Manage title")
            if let current = presentation.current {
                if presentation.edit {
                    NavigationLink("Edit Request") {
                        MediaEditView(result: result, requestID: current.id, media: media, onSave: reload)
                    }
                    .frame(minHeight: 44)
                }
                if presentation.deleteRequest {
                    Button("Delete Request", role: .destructive) { operation = .request(current.id) }
                        .tint(palette.negative)
                        .frame(minHeight: 44)
                }
            }
            if let id = presentation.deleteTitle {
                Button("Delete Title and Files", role: .destructive) { operation = .title(id) }
                    .tint(palette.negative)
                    .frame(minHeight: 44)
            }
            if let message {
                Text(message).font(Typeface.caption).foregroundStyle(palette.negative)
                Button("Reload Management") { Task { await reload() } }
            }
            if busy { ProgressView().accessibilityLabel("Loading title management") }
        }
        .buttonStyle(.bordered)
        .disabled(busy)
        .confirmationDialog(operation?.label ?? "", isPresented: Binding(
            get: { operation != nil },
            set: { if !$0 { operation = nil } }
        ), titleVisibility: .visible, presenting: operation) { action in
            Button(action.label, role: .destructive) { Task { await remove(action) } }
        } message: { action in
            Text(action.explanation(title: presentation.details.title))
        }
    }

    private func remove(_ action: Removal) async {
        guard !busy else { return }
        busy = true
        message = nil
        do {
            switch action {
            case .request(let id): try await media.deleteRequest(id: id)
            case .title(let id): try await media.deleteTitle(result, record: id)
            }
            onRequestRemoved()
        } catch {
            message = mediaManagementMessage(error)
        }
        busy = false
    }
}

private struct MediaEditView: View {
    @Environment(\.dismiss) private var dismiss
    let result: SeerrSearchResult
    let requestID: Int
    let media: MediaStore
    let onSave: () async -> Void

    @State private var editor: SeerrRequest?
    @State private var profiles: [HomelabMedia.QualityProfile] = []
    @State private var profileID: Int?
    @State private var defaultProfileLabel = ""
    @State private var seasons: [Int] = []
    @State private var selected: Set<Int> = []
    @State private var busy = false
    @State private var message: String?

    private var isTV: Bool { result.mediaType == .tv }
    private var canSave: Bool {
        editor != nil && !busy && (!isTV || !selected.isEmpty)
    }

    var body: some View {
        Form {
            if let message { Text(message).foregroundStyle(.secondary) }
            if editor != nil {
                if !profiles.isEmpty {
                    Picker("Quality profile", selection: $profileID) {
                        Text(defaultProfileLabel).tag(Int?.none)
                        if let profileID, !profiles.contains(where: { $0.id == profileID }) {
                            Text("Current profile").tag(Optional(profileID))
                        }
                        ForEach(profiles) { profile in
                            Text(profile.name).tag(Optional(profile.id))
                        }
                    }
                }
                if isTV {
                    Section("Requested seasons") {
                        ForEach(seasons, id: \.self) { number in
                            Toggle(number == 0 ? "Specials" : "Season \(number)", isOn: Binding(
                                get: { selected.contains(number) },
                                set: { enabled in
                                    if enabled { selected.insert(number) } else { selected.remove(number) }
                                }
                            ))
                        }
                    }
                }
                Button("Save") { Task { await save() } }.disabled(!canSave)
            } else if !busy {
                Button("Reload") { Task { await load() } }
            }
            if busy { ProgressView() }
        }
        .disabled(busy)
        .navigationTitle(editor?.is4k == true ? "Edit 4K Copy" : "Edit Title")
        .navigationBarBackButtonHidden(busy)
        .interactiveDismissDisabled(busy)
        .task { await load() }
    }

    private func load() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        message = nil
        editor = nil
        do {
            let plan = try await media.presentation(for: result, selected: requestID)
            guard plan.edit, let current = plan.current else { throw MediaManagementFailure.pendingRequestsOnly }
            profiles = plan.profiles
            defaultProfileLabel = plan.defaultLabel
            profileID = current.profileId
            seasons = plan.editSeasons
            selected = Set((current.seasons ?? []).map(\.seasonNumber))
            editor = current
        } catch {
            message = mediaManagementMessage(error)
        }
    }

    private func editorAfterPartialSave(_ updated: SeerrRequest) {
        editor = updated
        selected = Set((updated.seasons ?? []).map(\.seasonNumber))
        message = "Seerr saved the request. Some selected seasons were already covered by another request or available."
    }

    private func save() async {
        guard !busy, let editor else { return }
        busy = true
        message = nil
        defer { busy = false }
        do {
            let updated = try await media.updateRequest(editor, profileID: profileID, seasons: isTV ? selected.sorted() : nil)
            let savedSeasons = Set((updated.seasons ?? []).map(\.seasonNumber))
            if isTV, savedSeasons != selected {
                editorAfterPartialSave(updated)
                await onSave()
                return
            }
            await onSave()
            dismiss()
        } catch SeerrFailure.rejected(status: 409, message: _) {
            busy = false
            await load()
            if self.editor != nil { message = "Seerr approved this request. Review the current library settings before saving." }
        } catch {
            message = mediaManagementMessage(error)
        }
    }
}

enum MediaManagementFailure: LocalizedError {
    case pendingRequestsOnly

    var errorDescription: String? { "This request can no longer be edited." }
}

private func mediaManagementMessage(_ error: Error) -> String {
    (error as? SeerrFailure)?.displayMessage ?? error.localizedDescription
}
