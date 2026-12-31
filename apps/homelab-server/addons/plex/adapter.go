package plex

import (
	"context"
	"errors"
	"net/http"
	"net/url"
	"regexp"
	"sort"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/observability"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

const productName = "Plex"

// Library adapts the configured Plex server to the media library port.
type Library struct{ connection addon.Connection }

func (l Library) Name() string { return productName }

// open swaps a person's own grant for one that only works on the configured server.
// The stage prefix tells failures of different features apart in the logs.
func (l Library) open(ctx context.Context, access media.LibraryAccess, prefix string) (library, string, error) {
	client := library{l.connection, plexHeaders(access.Device)}
	identifier, err := client.connect(ctx)
	if err != nil {
		logFailure(ctx, prefix+"identity", err)
		return client, "", media.ErrUnavailable
	}
	if err := client.authorize(ctx, identifier, access.Token); err != nil {
		logFailure(ctx, prefix+"authorize", err)
		return client, "", media.ErrNoAccess
	}
	return client, identifier, nil
}

func (l Library) recent(ctx context.Context, access media.LibraryAccess) ([]metadata, string, error) {
	client, server, err := l.open(ctx, access, "")
	if err != nil {
		return nil, "", err
	}
	items, err := client.arrivals(ctx)
	if err != nil {
		logFailure(ctx, "arrivals", err)
		return nil, "", media.ErrUnavailable
	}
	return items, server, nil
}

func (l Library) Arrivals(ctx context.Context, access media.LibraryAccess) ([]media.Arrival, error) {
	items, server, err := l.recent(ctx, access)
	if err != nil {
		return nil, err
	}
	arrivals := make([]media.Arrival, 0, len(items))
	for _, item := range items {
		arrivals = append(arrivals, item.arrival(server))
	}
	return arrivals, nil
}

func (item metadata) arrival(server string) media.Arrival {
	thumb := item.GrandparentThumb
	if thumb == "" {
		thumb = item.Thumb
	}
	details := url.Values{"key": {"/library/metadata/" + item.RatingKey}}
	return media.Arrival{
		ID: server + ":" + item.RatingKey, Title: item.Title, Series: item.GrandparentTitle,
		Season: item.ParentIndex, Episode: item.Index, Summary: item.Summary, Artwork: artworkID(thumb),
		Link: "https://app.plex.tv/desktop/#!/server/" + url.PathEscape(server) + "/details?" + details.Encode(),
	}
}

// Only these two numbers from a request reach Plex, so nobody can ask for another path.
var (
	thumbPath  = regexp.MustCompile(`^/library/metadata/(\d+)/thumb/(\d+)$`)
	artworkIDs = regexp.MustCompile(`^(\d+)-(\d+)$`)
)

func artworkID(thumb string) string {
	parts := thumbPath.FindStringSubmatch(thumb)
	if parts == nil {
		return ""
	}
	return parts[1] + "-" + parts[2]
}

func (l Library) Artwork(ctx context.Context, access media.LibraryAccess, artwork string) (media.Image, error) {
	parts := artworkIDs.FindStringSubmatch(artwork)
	if parts == nil {
		return media.Image{}, media.ErrInvalid
	}
	client, _, err := l.open(ctx, access, "artwork_")
	if err != nil {
		return media.Image{}, err
	}
	endpoint := l.connection.Origin + "/library/metadata/" + parts[1] + "/thumb/" + parts[2]
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return media.Image{}, media.ErrInvalid
	}
	request.Header = client.headers
	request.Header.Set("Accept", "image/*")
	result, err := l.connection.Transport.RoundTrip(request)
	if err != nil {
		logFailure(ctx, "artwork", libraryFailure{category: observability.Category(err)})
		return media.Image{}, media.ErrUnavailable
	}
	if result.StatusCode != http.StatusOK {
		logFailure(ctx, "artwork", libraryFailure{category: "http_error", status: result.StatusCode})
		return media.Image{}, errors.Join(media.ErrUnavailable, result.Body.Close())
	}
	return media.Image{ContentType: result.Header.Get("Content-Type"), Body: result.Body}, nil
}

func (l Library) Watched(ctx context.Context, access media.LibraryAccess) []media.TitleID {
	client, _, err := l.open(ctx, access, "history_")
	if err != nil {
		return nil
	}
	sources, err := client.sections(ctx)
	if err != nil {
		logFailure(ctx, "history_sections", err)
		return nil
	}
	var seeds []seed
	for _, source := range sources {
		items, err := client.items(ctx, source, true)
		if err != nil {
			logFailure(ctx, "history_items", err)
			return nil
		}
		for _, item := range items {
			if seed, ok := watched(item, source.Type); ok {
				seeds = append(seeds, seed)
			}
		}
	}
	sort.SliceStable(seeds, func(first, second int) bool { return seeds[first].viewed > seeds[second].viewed })
	titles := make([]media.TitleID, 0, len(seeds))
	for _, seed := range seeds {
		titles = append(titles, seed.TitleID)
	}
	return titles
}

func plexHeaders(device string) http.Header {
	headers := make(http.Header)
	headers.Set("Accept", "application/json")
	headers.Set("X-Plex-Product", "Homelab iOS")
	headers.Set("X-Plex-Client-Identifier", strings.TrimSpace(device))
	return headers
}
