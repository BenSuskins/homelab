import HomelabCore
import SwiftUI

struct MediaView: View {
    @Environment(Session.self) private var session
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @State private var query = ""
    @FocusState private var searchIsFocused: Bool
    @State private var searchGroup = ""
    @State private var browsing = ""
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
                if hasQuery && media.isSignedIn {
                    searchSection
                } else {
                    activitySection
                    if media.isRestoring {
                        browseSkeleton("Restoring media session")
                    } else if media.isSignedIn {
                        sections
                    } else if offersSignIn {
                        MediaSignInCard().task { await media.loadSignInPrompt() }
                    }
                }
            }
            .screenMargins()
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .pinnedHeader { ScreenHeader(title: "Media", profileAction: { isShowingProfile = true }) }
        .task(id: SearchTask(query: query, isSignedIn: media.isSignedIn)) {
            guard media.isSignedIn else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            await media.search(query)
        }
        .task(id: media.signInGrant?.id) { await media.waitForSignIn() }
        // Runs again on the way back from Downloads or Requests, where the counts change.
        .task(id: ActivityTask(revision: media.requestsRevision, isRestoring: media.isRestoring, isSignedIn: media.isSignedIn)) {
            await media.refreshActivity()
        }
        .task(id: media.isSignedIn) { await media.refreshDiscovery(onlyMissing: true) }
        .task(id: [media.requestsRevision, media.hasLibraryAccess ? 1 : 0, media.discover == nil ? 0 : 1]) {
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            if session.displays("media.discovery") { await media.refreshSuggestions() }
        }
        .task(id: media.hasLibraryAccess) { await media.refreshArrivals(onlyMissing: true) }
        .refreshable { await refresh() }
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

    private struct ActivityTask: Equatable {
        let revision: Int
        let isRestoring, isSignedIn: Bool
    }

    private var offersSignIn: Bool {
        session.displays("media.discovery") || session.displays("media.requests")
            || session.displays("media.recently_added")
    }

    private func refresh() async {
        if hasQuery {
            await media.search(query)
            return
        }
        async let activity: Void = media.refreshActivity()
        async let requests: Void = media.refreshRequests()
        async let arrivals: Void = media.refreshArrivals()
        async let discovery: Void = media.refreshDiscovery()
        _ = await (activity, arrivals, requests, discovery)
    }

    @ViewBuilder private var sections: some View {
        if session.displays("media.recently_added"), media.hasLibraryAccess { arrivalsSection }
        if session.displays("media.discovery") {
            if let suggestions = media.suggestions, !suggestions.titles.isEmpty { suggestionsSection(suggestions) }
            if let failure = media.discoverFailure {
                RequestFailure(message: failure) { await media.refreshDiscovery() }
            }
            if let discover = media.discover {
                browseSection(discover)
            } else if media.discoverFailure == nil {
                browseSkeleton("Loading suggestions")
            }
        }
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

    private func seeAll(_ destination: MediaDestination, label: String) -> some View {
        NavigationLink(value: destination) {
            Text("See all")
                .font(Typeface.caption.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(label)
    }
}

// MARK: Activity

extension MediaView {
    @ViewBuilder private var activitySection: some View {
        if let activity = media.activity {
            let rows = activity.rows.filter { session.displays($0.view) && MediaDestination(view: $0.view) != nil }
            if !rows.isEmpty {
                RowCard(dividerInset: Metrics.textInset(after: Metrics.iconBadge)) {
                    ForEach(rows) { row in
                        NavigationLink(value: MediaDestination(view: row.view)) {
                            ValueRow(title: row.title, icon: row.symbol, iconTone: row.tone, value: row.detail,
                                     valueTone: row.tone == "warning" ? row.tone : "")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        } else if let failure = media.activityFailure {
            RequestFailure(message: failure) { await media.refreshActivity() }
        } else {
            SkeletonRows(count: 2).skeleton("Loading downloads and requests")
        }
    }
}

// MARK: Search

extension MediaView {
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
                    searchSkeleton
                } else if group.titles.isEmpty {
                    EmptyState(title: group.empty.title, message: group.empty.message, symbol: group.empty.symbol)
                } else {
                    PosterGrid(items: group.titles, select: { selection = $0 }, tile: { title in
                        MediaPosterTile(title: title, showsName: true)
                    })
                }
            }
        } else {
            searchSkeleton
        }
    }

    private var searchSkeleton: some View {
        SkeletonGrid(poster: SkeletonPoster(titleLines: 2)).skeleton("Searching")
    }
}

// MARK: Posters and Browse

extension MediaView {
    private var arrivalsSection: some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader("What’s New") {
                if media.arrivals?.isEmpty == false {
                    seeAll(.arrivals, label: "See all recent additions")
                }
            }
            if let failure = media.arrivalsFailure {
                RequestFailure(message: failure) { await media.refreshArrivals() }
            }
            if let arrivals = media.arrivals {
                if arrivals.isEmpty {
                    note(media.noArrivals)
                } else {
                    let limit = session.options("media.recently_added")?.limit ?? Int.max
                    PosterStrip(items: Array(arrivals.prefix(limit)), select: { arrivalSelection = $0 }, tile: { arrival in
                        ArrivalTile(arrival: arrival)
                    })
                }
            } else if media.arrivalsFailure == nil {
                SkeletonStrip(poster: SkeletonPoster(titleLines: 1)).skeleton("Loading recent additions")
            }
        }
    }

    private func suggestionsSection(_ page: SuggestionsPage) -> some View {
        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
            SectionHeader(page.title) { seeAll(.suggestions, label: "See all suggestions and their reasons") }
            strip(page.titles)
        }
    }

    @ViewBuilder
    private func browseSection(_ page: DiscoverPage) -> some View {
        if let section = page.sections.first(where: { $0.label == browsing }) ?? page.sections.first {
            VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                SectionHeader(page.heading)
                Picker(page.heading, selection: Binding(get: { section.label }, set: { browsing = $0 })) {
                    ForEach(page.sections) { Text($0.label).tag($0.label) }
                }
                .pickerStyle(.segmented)
                featured(section.featured)
                RowCard {
                    ForEach(section.rows) { row in
                        NavigationLink(value: row.genres ? MediaDestination.genres(row) : .titles(row)) {
                            ValueRow(title: row.label)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func featured(_ path: String) -> some View {
        if let titles = media.titles[path]?.titles {
            if titles.isEmpty { note("No suggestions available.") } else { strip(titles) }
        } else if let failure = media.pageFailures[path] {
            RequestFailure(message: failure) { await media.refreshTitles(path) }
        } else {
            SkeletonStrip().skeleton("Loading titles")
        }
    }

    private func strip(_ titles: [MediaTitle]) -> some View {
        let limit = session.options("media.discovery")?.limit ?? Int.max
        return PosterStrip(items: Array(titles.prefix(limit)), select: { selection = $0 }, tile: { title in
            MediaPosterTile(title: title)
        })
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Typeface.caption).foregroundStyle(palette.textSecondary)
    }
}

// MARK: Sign-in

private struct MediaSignInCard: View {
    @Environment(MediaStore.self) private var media
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                if let prompt = media.signInPrompt {
                    Label(prompt.title, systemImage: prompt.symbol)
                        .font(Typeface.headline)
                        .foregroundStyle(palette.textPrimary)
                    Text(prompt.message)
                        .font(Typeface.caption)
                        .foregroundStyle(palette.textSecondary)
                    button(prompt)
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
    private func button(_ prompt: SignInPrompt) -> some View {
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
}
