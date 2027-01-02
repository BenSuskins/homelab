package plex

import (
	"context"
	"encoding/json"
	"encoding/xml"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"slices"
	"sort"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// Provider error text may contain URLs or credentials; log only this safe classification.
type libraryFailure struct {
	category string
	status   int
}

func (failure libraryFailure) Error() string { return failure.category }
func logFailure(ctx context.Context, stage string, err error) {
	var failure libraryFailure
	category, status := "other", 0
	if errors.As(err, &failure) {
		category, status = failure.category, failure.status
	}
	if category == "cancelled" {
		return
	}
	slog.ErrorContext(ctx, "plex library operation failed", "stage", stage, "category", category, "upstream_status", status)
}

type library struct {
	addon.Connection
	headers http.Header
}

func (client library) read(ctx context.Context, endpoint string, target any) error {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return libraryFailure{category: "invalid_request"}
	}
	request.Header = client.headers.Clone()
	result, err := client.Transport.RoundTrip(request)
	if err != nil {
		return libraryFailure{category: upstream.Category(err)}
	}
	defer func() {
		if err := result.Body.Close(); err != nil {
			slog.ErrorContext(ctx, "failed to close connection")
		}
	}()
	if result.StatusCode != http.StatusOK {
		return libraryFailure{category: "http_error", status: result.StatusCode}
	}
	body := io.LimitReader(result.Body, 8<<20)
	if strings.Contains(result.Header.Get("Content-Type"), "xml") {
		err = xml.NewDecoder(body).Decode(target)
	} else {
		err = json.NewDecoder(body).Decode(target)
	}
	if err != nil {
		return libraryFailure{category: "decode"}
	}
	return nil
}

// Match the configured library before using a server-specific credential.
// Resource discovery may include servers shared by other households.
func (client library) connect(ctx context.Context) (string, error) {
	var identity struct {
		ID             string `xml:"machineIdentifier,attr"`
		MediaContainer struct{ MachineIdentifier string }
	}
	client.headers.Del("X-Plex-Token")
	if err := client.read(ctx, client.Origin+"/identity", &identity); err != nil {
		return "", err
	}
	identifier := identity.ID
	if identifier == "" {
		identifier = identity.MediaContainer.MachineIdentifier
	}
	if identifier == "" {
		return "", libraryFailure{category: "missing_identity"}
	}
	return identifier, nil
}

func (client library) authorize(ctx context.Context, identifier, token string) error {
	client.headers.Set("X-Plex-Token", token)
	var resources []struct{ ClientIdentifier, AccessToken string }
	if err := client.read(ctx, "https://clients.plex.tv/api/v2/resources", &resources); err != nil {
		return err
	}
	for _, resource := range resources {
		if resource.ClientIdentifier == identifier && resource.AccessToken != "" {
			client.headers.Set("X-Plex-Token", resource.AccessToken)
			return nil
		}
	}
	return libraryFailure{category: "not_shared"}
}

type (
	section  struct{ Key, Type string }
	metadata struct {
		RatingKey        string `json:"ratingKey"`
		Title            string `json:"title"`
		GrandparentTitle string `json:"grandparentTitle,omitempty"`
		ParentIndex      *int   `json:"parentIndex,omitempty"`
		Index            *int   `json:"index,omitempty"`
		Summary          string `json:"summary,omitempty"`
		AddedAt          int64  `json:"addedAt"`
		Thumb            string `json:"thumb,omitempty"`
		GrandparentThumb string `json:"grandparentThumb,omitempty"`
		// Plex sends both "guid" (a string) and "Guid" (a list). Go matches keys
		// case-insensitively, so without this field the string breaks Guids.
		GUID   string                `json:"guid,omitempty"`
		Guids  []struct{ ID string } `json:"Guid,omitempty"`
		Viewed int64                 `json:"lastViewedAt,omitempty"`
		Count  int                   `json:"viewCount,omitempty"`
		Leaves int                   `json:"viewedLeafCount,omitempty"`
	}
)

type seed struct {
	media.TitleID
	viewed int64
}

func (client library) items(ctx context.Context, source section, history bool) ([]metadata, error) {
	key, err := strconv.ParseUint(source.Key, 10, 64)
	if err != nil {
		return nil, libraryFailure{category: "invalid_section"}
	}
	query := url.Values{"type": {"1"}, "sort": {"addedAt:desc"}}
	client.headers.Set("X-Plex-Container-Start", "0")
	client.headers.Set("X-Plex-Container-Size", "24")
	if source.Type == "show" {
		query.Set("type", "4")
	}
	if history {
		client.headers.Set("X-Plex-Container-Size", "40")
		query.Set("includeGuids", "1")
		query.Set("sort", "lastViewedAt:desc")
		if source.Type == "show" {
			query.Set("type", "2")
		}
	}
	var result struct{ MediaContainer struct{ Metadata []metadata } }
	endpoint := client.Origin + "/library/sections/" + strconv.FormatUint(key, 10) + "/all?" + query.Encode()
	err = client.read(ctx, endpoint, &result)
	return result.MediaContainer.Metadata, err
}

func watched(item metadata, kind string) (seed, bool) {
	if item.Count <= 0 && item.Leaves <= 0 {
		return seed{}, false
	}
	for _, guid := range item.Guids {
		value, found := strings.CutPrefix(guid.ID, "tmdb://")
		identifier, err := strconv.Atoi(value)
		if found && err == nil && identifier > 0 {
			title := media.TitleID{Kind: media.Movie, ID: identifier}
			if kind == "show" {
				title.Kind = media.Series
			}
			return seed{title, item.Viewed}, true
		}
	}
	return seed{}, false
}

func (client library) sections(ctx context.Context) ([]section, error) {
	var sections struct{ MediaContainer struct{ Directory []section } }
	if err := client.read(ctx, client.Origin+"/library/sections", &sections); err != nil {
		return nil, err
	}
	return slices.DeleteFunc(
		sections.MediaContainer.Directory,
		func(source section) bool { return source.Type != "movie" && source.Type != "show" },
	), nil
}

func (client library) arrivals(ctx context.Context) ([]metadata, error) {
	sources, err := client.sections(ctx)
	if err != nil {
		return nil, err
	}
	arrivals := []metadata{}
	for _, source := range sources {
		items, err := client.items(ctx, source, false)
		if err != nil {
			return nil, err
		}
		arrivals = append(arrivals, items...)
	}
	sort.Slice(arrivals, func(first, second int) bool {
		left, right := arrivals[first], arrivals[second]
		if left.AddedAt == right.AddedAt {
			return left.RatingKey < right.RatingKey
		}
		return left.AddedAt > right.AddedAt
	})
	return arrivals[:min(24, len(arrivals))], nil
}
