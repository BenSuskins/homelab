import HomelabCore
import SwiftUI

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
                    browseSkeleton("Restoring media session")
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
            if media.discover == nil && media.discoverFailure == nil { browseSkeleton("Loading suggestions") }
            ForEach(media.discover?.rows ?? []) { row in
                if row.genres { genreSection(row) } else { titlesSection(row) }
            }
        }
        if session.displays("media.requests") { requestsLink }
    }

    private func browseSkeleton(_ label: String) -> some View {
        VStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                    SectionHeader("Suggestions")
                    SkeletonStrip()
                }
            }
        }
        .skeleton(label)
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
                    SkeletonActionRow().skeleton("Loading sign-in")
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
                    SkeletonGrid().skeleton("Searching")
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
            SkeletonGrid().skeleton("Searching")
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
                SkeletonStrip().skeleton("Loading recent additions")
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
                SkeletonStrip().skeleton("Loading suggestions")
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
                SkeletonStrip(poster: SkeletonPoster(aspectRatio: 16.0 / 9, titleLines: 1), width: 150)
                    .skeleton("Loading genres")
            }
        }
    }
}
