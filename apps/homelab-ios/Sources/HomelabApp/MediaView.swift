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
            results = []
            searchFailure = nil
            return
        }
        isLoading = true
        searchFailure = nil
        do { results = try await client.search(searchQuery) }
        catch {
            results = []
            if (error as? SeerrFailure) == .signedOut {
                handle(error)
            } else {
                let seerrFailure = error as? SeerrFailure
                searchFailure = seerrFailure?.displayMessage ?? error.localizedDescription
            }
        }
        isLoading = false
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

    func refreshRequests() async {
        guard isSignedIn else { return }
        do { requests = try await client.requests() }
        catch {
            handle(error)
        }
    }

    func signOut() async {
        do {
            try await client.signOut()
            isSignedIn = false
            requests = []
            results = []
        } catch {
            handle(error)
        }
    }

    private func handle(_ error: Error) {
        let seerrFailure = error as? SeerrFailure
        failure = seerrFailure?.displayMessage ?? error.localizedDescription
        guard seerrFailure == .signedOut else { return }
        isSignedIn = false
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
                    searchSection
                    if let failure = media.searchFailure {
                        RequestFailure(message: failure) {
                            await media.search(query)
                        }
                    }
                    if let failure = media.failure {
                        RequestFailure(message: failure) {
                            if query.isEmpty { await media.refreshRequests() }
                            else { await media.search(query) }
                        }
                    }
                    requestsSection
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
        .task(id: query) {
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
        .refreshable { await media.refreshRequests() }
        .sheet(isPresented: $isShowingProfile) { ProfileView() }
        .sheet(item: $selection) { result in
            NavigationStack {
                MediaDetailView(result: result, media: media)
            }
            .presentationDetents([.large])
        }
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

    private var requestsSection: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("Your requests") {
                Button {
                    Task { await media.refreshRequests() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Refresh requests")
            }
            if media.requests.isEmpty {
                EmptyState(title: "No requests yet", message: "Titles you request will appear here.")
            } else {
                Card(padding: 0) {
                    VStack(spacing: 0) {
                        ForEach(Array(media.requests.enumerated()), id: \.element.id) { index, request in
                            if index > 0 { Divider().overlay(palette.border) }
                            RequestCard(request: request, resolvedTitle: media.requestTitles[request.id])
                                .task(id: request.id) { await media.resolveTitle(for: request) }
                        }
                    }
                }
            }
            Button("Sign out of Seerr", role: .destructive) {
                Task { await media.signOut() }
            }
            .frame(minHeight: 44)
        }
    }
}

private struct SearchResultCard: View {
    @Environment(\.palette) private var palette
    let result: SeerrSearchResult

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                poster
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

    private var poster: some View {
        Group {
            if let path = result.posterPath,
               let url = URL(string: "https://image.tmdb.org/t/p/w185\(path)") {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    posterPlaceholder
                }
            } else { posterPlaceholder }
        }
        .frame(width: 56, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var posterPlaceholder: some View {
        Rectangle().fill(palette.surfaceRaised)
            .overlay(Image(systemName: "film").foregroundStyle(palette.textTertiary))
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
                if result.mediaType == .tv, let seasons = details?.seasons {
                    seasonPicker(seasons)
                }
                if let overview = details?.overview, !overview.isEmpty {
                    Text(overview).font(Typeface.body).foregroundStyle(palette.textSecondary)
                }
                if let message { Text(message).font(Typeface.caption).foregroundStyle(palette.negative) }
                requestButton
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
        VStack(alignment: .leading, spacing: 8) {
            Text(result.title).font(Typeface.title).foregroundStyle(palette.textPrimary)
            Text(result.mediaType == .movie ? "Movie" : "TV series")
                .font(Typeface.caption).foregroundStyle(palette.textSecondary)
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
                if await media.submit(result, seasons: seasons) { dismiss() }
                else { message = media.failure ?? "The request could not be sent. Try again." }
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
