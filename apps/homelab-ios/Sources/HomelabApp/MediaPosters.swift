import HomelabCore
import SwiftUI
import UIKit

struct MediaPosterTile: View {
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

struct PosterTile<Artwork: View>: View {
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

struct LibraryPoster: View {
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

func posterColumns(for textSize: DynamicTypeSize) -> [GridItem] {
    textSize.isAccessibilitySize
        ? [GridItem(.flexible())]
        : [GridItem(.adaptive(minimum: 100, maximum: 170), spacing: 12)]
}

struct RequestPosterTile: View {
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

struct MediaPoster: View {
    let path: String?
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        MediaArtwork(path: path, aspectRatio: width / height)
            .frame(width: width, height: height)
    }
}

struct MediaArtwork: View {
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
