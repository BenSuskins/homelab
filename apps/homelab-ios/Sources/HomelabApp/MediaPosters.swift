import HomelabCore
import SwiftUI
import UIKit

/// A title's poster, with one small mark for how it is getting on. The poster itself says
/// which title it is, so only search results add the name.
struct MediaPosterTile: View {
    @Environment(\.palette) private var palette
    let title: MediaTitle
    var showsName = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MediaArtwork(path: title.poster, aspectRatio: 2.0 / 3, name: showsName ? nil : title.title)
                .overlay(alignment: .topTrailing) {
                    if let badge = title.badge { PosterMark(badge: badge) }
                }
            if showsName {
                Text(title.title)
                    .font(Typeface.caption.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2, reservesSpace: true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title.title, title.badge?.label].compactMap { $0 }.joined(separator: ", "))
    }
}

private struct PosterMark: View {
    @Environment(\.palette) private var palette
    let badge: AddonComponent

    var body: some View {
        Image(systemName: badge.symbol)
            .font(Typeface.badge)
            .foregroundStyle(palette.canvas)
            .frame(width: 24, height: 24)
            .background(badge.tint(palette), in: Circle())
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .padding(8)
    }
}

/// A recent addition, captioned with the episode or the kind.
struct ArrivalTile: View {
    @Environment(\.palette) private var palette
    let arrival: LibraryArrival

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle()
                .fill(palette.surfaceRaised)
                .aspectRatio(2.0 / 3, contentMode: .fit)
                .overlay { ArrivalImage(arrival: arrival) { PosterName(name: arrival.title) } }
                .clipShape(RoundedRectangle(cornerRadius: Metrics.innerCorner))
            if let subtitle = arrival.subtitle {
                Text(subtitle)
                    .font(Typeface.caption)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([arrival.title, arrival.subtitle].compactMap { $0 }.joined(separator: ", "))
    }
}

/// The library's own picture for an arrival, filling whatever it is laid over.
struct ArrivalImage<Placeholder: View>: View {
    @Environment(MediaStore.self) private var media
    @State private var image: UIImage?
    let arrival: LibraryArrival
    @ViewBuilder let placeholder: () -> Placeholder

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() } else { placeholder() }
        }
        .task(id: arrival.id) { image = await media.artwork(for: arrival) }
    }
}

/// Stands in for a poster that is missing or still loading.
private struct PosterName: View {
    @Environment(\.palette) private var palette
    let name: String

    var body: some View {
        Text(name)
            .font(Typeface.caption.weight(.semibold))
            .foregroundStyle(palette.textSecondary)
            .multilineTextAlignment(.center)
            .minimumScaleFactor(0.7)
            .padding(8)
    }
}

/// One row of posters that runs off the edge of the screen.
struct PosterStrip<Item: Identifiable, Tile: View>: View {
    static var width: CGFloat { 120 }

    let items: [Item]
    let select: (Item) -> Void
    @ViewBuilder let tile: (Item) -> Tile

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(items) { item in
                    Button { select(item) } label: { tile(item).frame(width: Self.width) }
                        .buttonStyle(.plain)
                }
            }
        }
        .fullWidthStrip()
    }
}

struct PosterGrid<Item: Identifiable, Tile: View>: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let items: [Item]
    let select: (Item) -> Void
    @ViewBuilder let tile: (Item) -> Tile

    var body: some View {
        LazyVGrid(columns: posterColumns(for: textSize), alignment: .leading, spacing: 12) {
            ForEach(items) { item in
                Button { select(item) } label: { tile(item) }
                    .buttonStyle(.plain)
            }
        }
    }
}

func posterColumns(for textSize: DynamicTypeSize) -> [GridItem] {
    textSize.isAccessibilitySize
        ? [GridItem(.flexible())]
        : [GridItem(.adaptive(minimum: 100, maximum: 170), spacing: 12)]
}

struct MediaArtwork: View {
    @Environment(\.palette) private var palette
    let path: String?
    let aspectRatio: CGFloat
    var size = "w342"
    /// Takes the picture's place when there isn't one.
    var name: String? = nil

    var body: some View {
        Rectangle()
            .fill(palette.surfaceRaised)
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                MediaImage(path: path, size: size) {
                    if let name {
                        PosterName(name: name)
                    } else {
                        Image(systemName: "film").foregroundStyle(palette.textTertiary)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Metrics.innerCorner))
            .accessibilityHidden(true)
    }
}

/// A picture from the catalogue, filling whatever it is laid over.
struct MediaImage<Placeholder: View>: View {
    let path: String?
    var size = "w342"
    @ViewBuilder let placeholder: () -> Placeholder

    private var url: URL? {
        guard let path, path.hasPrefix("/"), !path.contains("..") else { return nil }
        return URL(string: "/t/p/\(size)\(path)")
    }

    var body: some View {
        if let url {
            BackendImage(url: url) { $0.resizable().scaledToFill() } placeholder: { placeholder() }
        } else {
            placeholder()
        }
    }
}
