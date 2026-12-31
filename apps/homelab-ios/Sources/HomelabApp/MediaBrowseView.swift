import HomelabCore
import SwiftUI

struct GenreTile: View {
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
            } else if let failure = media.pageFailures[row.path] {
                RequestFailure(message: failure) { await media.refreshGenres(row.path) }
                    .padding(.horizontal, Metrics.gutter)
            } else {
                SkeletonGrid(poster: SkeletonPoster(aspectRatio: 16.0 / 9, titleLines: 1))
                    .skeleton("Loading genres")
                    .screenMargins()
                    .task { await media.refreshGenres(row.path) }
            }
        }
        .pushedScreen(row.title)
    }
}

/// Every suggestion, on shelves that say why it was picked.
struct MediaSuggestionsView: View {
    @Environment(MediaStore.self) private var media
    @State private var selection: MediaTitle?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.sectionSpacing) {
                if let shelves = media.suggestions?.shelves {
                    ForEach(shelves) { shelf in
                        VStack(alignment: .leading, spacing: Metrics.cardSpacing) {
                            SectionHeader(shelf.title)
                            PosterStrip(items: shelf.titles, select: { selection = $0 }, tile: { title in
                                MediaPosterTile(title: title)
                            })
                        }
                    }
                } else {
                    EmptyState(title: "No suggestions", message: "Return to Media to refresh them.")
                }
            }
            .screenMargins()
        }
        .pushedScreen(media.suggestions?.title ?? "For you")
        .sheet(item: $selection) { title in
            NavigationStack { MediaDetailView(title: title, media: media) }
                .presentationDetents([.large])
        }
    }
}

struct MediaArrivalsView: View {
    @Environment(MediaStore.self) private var media
    @State private var selection: LibraryArrival?

    var body: some View {
        ScrollView {
            if let arrivals = media.arrivals, !arrivals.isEmpty {
                PosterGrid(items: arrivals, select: { selection = $0 }, tile: { ArrivalTile(arrival: $0) })
                    .screenMargins()
            } else if let failure = media.arrivalsFailure {
                RequestFailure(message: failure) { await media.refreshArrivals() }
                    .padding(.horizontal, Metrics.gutter)
            } else {
                SkeletonGrid(poster: SkeletonPoster(titleLines: 1))
                    .skeleton("Loading recent additions")
                    .screenMargins()
                    .task { await media.refreshArrivals() }
            }
        }
        .pushedScreen("What’s New")
        .sheet(item: $selection) { arrival in
            NavigationStack { MediaArrivalDetailView(arrival: arrival, media: media) }
                .presentationDetents([.large])
        }
    }
}

struct MediaTitlesView: View {
    @Environment(MediaStore.self) private var media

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
                    SkeletonGrid().skeleton("Restoring media session")
                } else if !media.isSignedIn {
                    EmptyState(title: "Media is signed out", message: "Return to Media to sign in.")
                } else {
                    content
                }
            }
            .screenMargins()
        }
        .pushedScreen(row.title)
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
            PosterGrid(items: shown, select: { selection = $0 }, tile: { MediaPosterTile(title: $0) })
        } else if let empty, failure == nil {
            EmptyState(title: empty.title, message: empty.message, symbol: empty.symbol)
        }
        if let failure, let failedPath {
            RequestFailure(message: failure) { await load(failedPath) }
        } else if isLoading {
            SkeletonGrid(count: shown.isEmpty ? 9 : 3).skeleton("Loading titles")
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

struct MediaArrivalDetailView: View {
    let arrival: LibraryArrival
    let media: MediaStore
    @State private var title: MediaTitle?

    var body: some View {
        MediaDetailView(title: title, name: arrival.title, media: media, arrival: arrival)
            .task(id: arrival.id) { title = await media.title(for: arrival) }
    }
}
