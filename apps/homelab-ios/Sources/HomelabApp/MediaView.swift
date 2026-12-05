import HomelabCore
import Observation
import SwiftUI

@Observable @MainActor
final class MediaStore {
    private let client: SeerrClient
    let isDemo: Bool
    private let plex: PlexPINClient
    private(set) var isSignedIn = false
    private(set) var isLoading = false
    private(set) var results: [SeerrSearchResult] = []
    private(set) var searchFailure: String?
    private(set) var suggestions: [SeerrMediaType: [SeerrSearchResult]] = [:]
    private(set) var discoveryFailures: [SeerrMediaType: String] = [:]
    private var loadingSuggestions: Set<SeerrMediaType> = []
    private(set) var isLoadingRequests = false
    private(set) var hasLoadedRequests = false
    private(set) var requestsFailure: String?
    private(set) var requests: [SeerrRequest] = []
    private(set) var requestTitles: [Int: String] = [:]
    private(set) var pinGrant: PlexPINGrant?
    private(set) var failure: String?
    private var loadingRequestTitles: Set<Int> = []
    private var hasRestored = false

    init(isDemo: Bool = false) {
        self.isDemo = isDemo
        let preferences = UserDefaults.standard
        let identifierKey = "plex.clientIdentifier"
        let clientIdentifier = preferences.string(forKey: identifierKey) ?? UUID().uuidString
        preferences.set(clientIdentifier, forKey: identifierKey)
        plex = PlexPINClient(clientIdentifier: clientIdentifier)
        #if targetEnvironment(simulator)
        let tokens = InMemoryTokenStore()
        #else
        let tokens = KeychainTokenStore(account: "seerr-session")
        #endif
        client = isDemo ? SeerrClient(transport: DemoSeerrTransport(), tokens: InMemoryTokenStore(token: "demo")) : SeerrClient(tokens: tokens)
    }

    func restore() async {
        guard !hasRestored else { return }
        hasRestored = true
        isSignedIn = await client.hasSession()
        if isSignedIn { await refreshRequests() }
    }

    func beginLogin() async -> URL? {
        failure = nil
        do {
            let grant = try await plex.createGrant()
            pinGrant = grant
            return grant.authorizationURL
        } catch {
            failure = error.displayMessage
            return nil
        }
    }

    func completeLogin(using token: String) async {
        do {
            try await client.login(plexToken: token)
            pinGrant = nil
            isSignedIn = true
            await refreshRequests()
        } catch {
            failure = error.displayMessage
            pinGrant = nil
        }
    }

    func pollPIN() async -> String? {
        guard let pinGrant else { return nil }
        do { return try await plex.poll(pinGrant) }
        catch {
            failure = error.displayMessage
            self.pinGrant = nil
            return nil
        }
    }

    func search(_ query: String) async {
        let searchQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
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
            if !Task.isCancelled, isSignedIn { results = matches }
        } catch {
            guard !Task.isCancelled, isSignedIn else { return }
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

    func details(for result: SeerrSearchResult) async throws -> SeerrMediaDetails {
        do { return try await client.details(for: result) }
        catch {
            handle(error)
            throw error
        }
    }

    func resolveTitle(for request: SeerrRequest) async {
        guard requestTitles[request.id] == nil,
              !loadingRequestTitles.contains(request.id),
              let media = request.media,
              media.title == nil,
              media.name == nil,
              let mediaType = media.mediaType,
              let mediaId = media.tmdbId,
              mediaType == .movie || mediaType == .tv else { return }

        loadingRequestTitles.insert(request.id)
        defer { loadingRequestTitles.remove(request.id) }
        do {
            let details = try await client.details(for: mediaType, id: mediaId)
            requestTitles[request.id] = details.title
        } catch {
            handle(error)
        }
    }

    func submit(_ result: SeerrSearchResult, seasons: SeerrSeasonSelection? = nil) async -> Bool {
        guard !isDemo else { return false }
        do {
            _ = try await client.request(result, seasons: seasons)
            await refreshRequests()
            return true
        } catch {
            handle(error)
            return false
        }
    }

    func popularMovies(page: Int) async throws(SeerrFailure) -> SeerrDiscoveryPage {
        do { return try await client.popularPage(.movie, page: page) }
        catch {
            if error == .signedOut { handle(error) }
            throw error
        }
    }

    func refreshSuggestions(onlyMissing: Bool = false) async {
        async let movies: Void = refreshSuggestions(for: .movie, onlyMissing: onlyMissing)
        async let shows: Void = refreshSuggestions(for: .tv, onlyMissing: onlyMissing)
        _ = await (movies, shows)
    }

    func refreshSuggestions(for type: SeerrMediaType, onlyMissing: Bool = false) async {
        if onlyMissing, suggestions[type] != nil { return }
        guard isSignedIn, loadingSuggestions.insert(type).inserted else { return }
        defer { loadingSuggestions.remove(type) }
        discoveryFailures[type] = nil
        do {
            let titles = try await client.popular(type)
            guard isSignedIn, !Task.isCancelled else { return }
            suggestions[type] = titles
        } catch {
            guard isSignedIn, !Task.isCancelled else { return }
            if error == .signedOut { handle(error) }
            else { discoveryFailures[type] = error.displayMessage }
        }
    }

    func refreshRequests() async {
        guard isSignedIn, !isLoadingRequests else { return }
        isLoadingRequests = true
        defer { isLoadingRequests = false }
        requestsFailure = nil
        do {
            let updatedRequests = try await client.requests()
            guard isSignedIn, !Task.isCancelled else { return }
            requests = updatedRequests
            hasLoadedRequests = true
        } catch {
            guard isSignedIn, !Task.isCancelled else { return }
            if error == .signedOut { handle(error) }
            else { requestsFailure = error.displayMessage }
        }
    }

    func signOut() async {
        failure = nil
        do {
            try await client.signOut()
            clearSessionContent()
        } catch {
            handle(error)
        }
    }

    private func handle(_ error: Error) {
        let seerrFailure = error as? SeerrFailure
        failure = seerrFailure?.displayMessage ?? error.localizedDescription
        if seerrFailure == .signedOut { clearSessionContent() }
    }

    private func clearSessionContent() {
        isSignedIn = false
        isLoading = false
        suggestions = [:]
        discoveryFailures = [:]
        requestsFailure = nil
        hasLoadedRequests = false
        searchFailure = nil
        requests = []
        results = []
        requestTitles = [:]
    }
}

struct MediaView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL
    @State private var query = ""
    @State private var selection: SeerrSearchResult?
    @State private var isShowingProfile = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if media.isSignedIn {
                    searchField
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        requestsLink
                        discoverySection("Popular movies", type: .movie)
                        discoverySection("Popular TV shows", type: .tv)
                    } else if let failure = media.searchFailure {
                        RequestFailure(message: failure) { await media.search(query) }
                    } else {
                        searchSection
                    }
                } else {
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
            await media.refreshSuggestions(onlyMissing: true)
        }
        .refreshable {
            if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await media.refreshSuggestions()
            } else {
                await media.search(query)
            }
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
            if media.isLoading {
                ProgressView("Searching Seerr…")
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if !query.isEmpty && media.results.isEmpty && media.searchFailure == nil {
                EmptyState(title: "No titles found", message: "Try another movie or TV title.")
            } else {
                ForEach(media.results) { result in
                    Button { selection = result } label: {
                        SearchResultCard(result: result)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(palette.textTertiary)
            TextField("Search movies and TV", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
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
                    Text("Your requests")
                        .font(Typeface.headline)
                        .foregroundStyle(palette.textPrimary)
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

    private func discoverySection(_ title: String, type: SeerrMediaType) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(title) {
                if type == .movie, media.suggestions[.movie]?.isEmpty == false {
                    NavigationLink(value: MediaDestination.popularMovies) {
                        Text("See All")
                            .font(Typeface.caption.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("See all popular movies")
                }
            }
            if let failure = media.discoveryFailures[type] {
                RequestFailure(message: failure) { await media.refreshSuggestions(for: type) }
            }
            if let titles = media.suggestions[type] {
                if titles.isEmpty {
                    Text("No suggestions available.")
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(titles) { result in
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
            } else if media.discoveryFailures[type] == nil {
                ProgressView("Loading suggestions…")
            }
        }
    }
}

struct PopularMoviesView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize

    @State private var movies: [SeerrSearchResult]?
    @State private var nextPage = 1
    @State private var lastPage: Int?
    @State private var failedPage: Int?
    @State private var failure: String?
    @State private var isLoading = false
    @State private var selection: SeerrSearchResult?

    private var columns: [GridItem] {
        textSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 100, maximum: 170), spacing: 12)]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if !media.isSignedIn {
                    EmptyState(title: "Seerr is disconnected", message: "Return to Media to sign in with Plex.")
                } else {
                    let titles = movies ?? media.suggestions[.movie] ?? []
                    if !titles.isEmpty {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                            ForEach(titles) { movie in
                                Button { selection = movie } label: {
                                    MediaPosterTile(result: movie)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else if movies != nil, failure == nil {
                        EmptyState(title: "No popular movies", message: "Pull down to refresh Seerr.")
                    }

                    if let failure, let failedPage {
                        RequestFailure(message: failure) { await load(page: failedPage) }
                    } else if isLoading {
                        ProgressView("Loading movies…")
                    } else if let lastPage, nextPage <= lastPage {
                        Button("Load more movies") { Task { await load(page: nextPage) } }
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
            ScreenHeader(title: "Popular movies", backTitle: "Media", onBack: { dismiss() })
                .padding(.horizontal, Metrics.gutter)
                .padding(.bottom, 8)
                .background(palette.canvas)
        }
        .task { if movies == nil { await load(page: 1) } }
        .refreshable { await load(page: 1) }
        .sheet(item: $selection) { movie in
            NavigationStack { MediaDetailView(result: movie, media: media) }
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
            let response = try await media.popularMovies(page: page)
            guard !Task.isCancelled, media.isSignedIn else { return }
            var updated = page == 1 ? [] : (movies ?? [])
            var seen = Set(updated.map(\.id))
            updated.append(contentsOf: response.results.filter { seen.insert($0.id).inserted })
            movies = updated
            nextPage = page + 1
            lastPage = response.results.isEmpty ? page : (response.totalPages ?? (page == 1 ? nil : lastPage))
        } catch {
            guard !Task.isCancelled, media.isSignedIn else { return }
            failure = error.displayMessage
            failedPage = page
        }
    }
}

private struct MediaPosterTile: View {
    @Environment(\.palette) private var palette
    let result: SeerrSearchResult

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MediaArtwork(path: result.posterPath, aspectRatio: 2.0 / 3)
                .fixedSize(horizontal: false, vertical: true)
            Text(result.title)
                .font(Typeface.caption.weight(.semibold))
                .foregroundStyle(palette.textPrimary)
                .multilineTextAlignment(.leading)
                .lineLimit(2, reservesSpace: true)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .accessibilityLabel(result.title)
    }
}

struct MediaRequestsView: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                if !media.isSignedIn {
                    EmptyState(title: "Seerr is disconnected", message: "Return to Media to sign in with Plex.")
                } else {
                    if let failure = media.requestsFailure {
                        RequestFailure(message: failure) { await media.refreshRequests() }
                    }
                    if media.requests.isEmpty {
                        if media.requestsFailure == nil {
                            if media.hasLoadedRequests {
                                EmptyState(title: "No requests yet", message: "Titles you request will appear here.")
                            } else {
                                ProgressView("Loading requests…")
                            }
                        }
                    } else {
                        Card(padding: 0) {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(media.requests.enumerated()), id: \.element.id) { index, request in
                                    if index > 0 { Divider().overlay(palette.border).padding(.horizontal, 16) }
                                    RequestCard(request: request, resolvedTitle: media.requestTitles[request.id])
                                        .task(id: request.id) { await media.resolveTitle(for: request) }
                                }
                            }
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
                ScreenHeader(title: "Your requests", backTitle: "Media", onBack: { dismiss() })
                if media.isSignedIn {
                    Button {
                        Task { await media.refreshRequests() }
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
        .task { await media.refreshRequests() }
        .refreshable { await media.refreshRequests() }
    }
}

private struct SearchResultCard: View {
    @Environment(\.palette) private var palette
    let result: SeerrSearchResult

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                MediaPoster(path: result.posterPath, width: 56, height: 84)
                VStack(alignment: .leading, spacing: 6) {
                    Text(result.title)
                        .font(Typeface.body.weight(.semibold))
                        .foregroundStyle(palette.textPrimary)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 6) {
                        Pill(text: result.mediaType == .movie ? "Movie" : "TV", tint: palette.accent)
                        if let date = result.releaseDate, date.count >= 4 {
                            Text(String(date.prefix(4)))
                        }
                    }
                    .font(Typeface.footnote)
                    .foregroundStyle(palette.textSecondary)
                    if result.hasRequest {
                        Label("Already requested", systemImage: "checkmark.circle.fill")
                            .font(Typeface.footnote)
                            .foregroundStyle(palette.positive)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(Typeface.footnote.weight(.semibold))
                    .foregroundStyle(palette.textTertiary)
                    .frame(minHeight: 44)
            }
        }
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
                   let url = URL(string: "https://image.tmdb.org/t/p/\(size)\(path)") {
                    AsyncImage(url: url) { image in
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

private struct RequestCard: View {
    @Environment(\.palette) private var palette
    let request: SeerrRequest
    let resolvedTitle: String?

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                Text(resolvedTitle ?? request.media?.displayTitle ?? "Media request")
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Pill(text: requestStatus(request.status), tint: requestTint(request.status))
                    Pill(text: availability(request.media?.status), tint: availabilityTint(request.media?.status))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 64, alignment: .leading)
    }

    private func requestStatus(_ status: Int) -> String {
        switch status {
        case 1: "Pending"
        case 2: "Approved"
        case 3: "Declined"
        case 4: "Failed"
        case 5: "Completed"
        default: "Request status unknown"
        }
    }
    private func requestTint(_ status: Int) -> Color {
        switch status {
        case 2, 5: palette.positive
        case 3, 4: palette.negative
        default: palette.warning
        }
    }
    private func availability(_ status: Int?) -> String {
        SeerrMediaAvailability.label(for: status)
    }
    private func availabilityTint(_ status: Int?) -> Color {
        switch SeerrMediaAvailability(rawValue: status ?? 0) {
        case .available: palette.positive
        case .downloading, .partlyAvailable: palette.accent
        case .blocklisted, .deleted: palette.negative
        default: palette.textSecondary
        }
    }
}

private struct MediaDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var details: SeerrMediaDetails?
    @State private var selectedSeasons: Set<Int> = []
    @State private var allSeasons = true
    @State private var isRequesting = false
    @State private var message: String?

    let result: SeerrSearchResult
    let media: MediaStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                hero
                if let overview = details?.overview ?? result.overview, !overview.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionHeader("Overview")
                        Text(overview).font(Typeface.body).foregroundStyle(palette.textSecondary)
                    }
                }
                if result.mediaType == .tv, let seasons = details?.seasons, !seasons.isEmpty {
                    seasonPicker(seasons)
                }
                if let message { Text(message).font(Typeface.caption).foregroundStyle(palette.negative) }
                requestButton
                if let cast = details?.cast, !cast.isEmpty {
                    castSection(cast)
                }
            }
            .padding(Metrics.gutter)
        }
        .navigationTitle(result.title)
        .navigationBarTitleDisplayMode(.inline)
        .screenBackground()
        .task(id: result.id) {
            do { details = try await media.details(for: result) }
            catch let failure as SeerrFailure { message = failure.displayMessage }
            catch { message = "Could not load title details." }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { dismiss() }.frame(minHeight: 44)
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let backdrop = details?.backdropPath {
                MediaArtwork(path: backdrop, aspectRatio: 16.0 / 9, size: "w780")
                titleBlock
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

    private var summaryLine: String {
        var fields = [result.mediaType == .movie ? "Movie" : "TV series"]
        if let date = details?.releaseDate ?? result.releaseDate,
           date.count >= 4, let year = Int(date.prefix(4)), year > 0 {
            fields.append(String(year))
        }
        if result.mediaType == .movie, let runtime = details?.runtime, runtime > 0 {
            let hours = runtime / 60
            let minutes = runtime % 60
            let duration = [hours > 0 ? "\(hours) hr" : nil, minutes > 0 ? "\(minutes) min" : nil]
                .compactMap { $0 }
                .joined(separator: " ")
            fields.append(duration)
        } else if result.mediaType == .tv, let runtime = details?.episodeRunTime.first(where: { $0 > 0 }) {
            fields.append("\(runtime) min per episode")
        }
        return fields.joined(separator: " · ")
    }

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

    private func seasonPicker(_ seasons: [SeerrSeason]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader("Seasons")
            Toggle("All seasons", isOn: $allSeasons)
                .tint(palette.accent)
                .frame(minHeight: 44)
            if !allSeasons {
                ForEach(seasons.filter { $0.seasonNumber > 0 }) { season in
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

    private var requestButton: some View {
        Button {
            Task {
                isRequesting = true
                let seasons: SeerrSeasonSelection? = result.mediaType == .tv
                    ? (allSeasons ? .all : .selected(selectedSeasons.sorted()))
                    : nil
                if await media.submit(result, seasons: seasons) {
                    dismiss()
                    await media.refreshSuggestions(for: result.mediaType)
                } else {
                    message = media.failure ?? "The request could not be sent. Try again."
                }
                isRequesting = false
            }
        } label: {
            Group {
                if isRequesting { ProgressView().frame(maxWidth: .infinity, minHeight: 50) }
                else { Text(media.isDemo ? "Requests unavailable in demo" : (result.hasRequest ? "Already requested" : "Request title")).frame(maxWidth: .infinity, minHeight: 50) }
            }
        }
        .buttonStyle(.borderedProminent)
        .disabled(media.isDemo || result.hasRequest || isRequesting || (result.mediaType == .tv && !allSeasons && selectedSeasons.isEmpty))
    }
}
