package plex

import (
	"context"
	"encoding/json"
	"encoding/xml"
	"errors"
	"io"
	"net/http"
	"net/url"
	"slices"
	"sort"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

type library struct {
	addon.Connection
	headers http.Header
}

func (client library) read(ctx context.Context, endpoint string, target any) error {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return err
	}
	request.Header = client.headers.Clone()
	result, err := client.Transport.RoundTrip(request)
	if err != nil {
		return err
	}
	defer result.Body.Close()
	if result.StatusCode != http.StatusOK {
		return errors.New("library unavailable")
	}
	body := io.LimitReader(result.Body, 8<<20)
	if strings.Contains(result.Header.Get("Content-Type"), "xml") {
		return xml.NewDecoder(body).Decode(target)
	}
	return json.NewDecoder(body).Decode(target)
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
		return "", errors.New("missing library identity")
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
	return errors.New("library not shared with this account")
}

type section struct{ Key, Type string }
type metadata struct {
	RatingKey        string                `json:"ratingKey"`
	Title            string                `json:"title"`
	GrandparentTitle string                `json:"grandparentTitle,omitempty"`
	ParentIndex      *int                  `json:"parentIndex,omitempty"`
	Index            *int                  `json:"index,omitempty"`
	Summary          string                `json:"summary,omitempty"`
	AddedAt          int64                 `json:"addedAt"`
	Thumb            string                `json:"thumb,omitempty"`
	GrandparentThumb string                `json:"grandparentThumb,omitempty"`
	Guids            []struct{ ID string } `json:"Guid,omitempty"`
	Viewed           int64                 `json:"lastViewedAt,omitempty"`
	Count            int                   `json:"viewCount,omitempty"`
	Leaves           int                   `json:"viewedLeafCount,omitempty"`
}
type Seed struct {
	Type   string `json:"type"`
	ID     int    `json:"id"`
	viewed int64
}

func (client library) items(ctx context.Context, source section, history bool) ([]metadata, error) {
	key, err := strconv.ParseUint(source.Key, 10, 64)
	if err != nil {
		return nil, err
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

func watched(item metadata, kind string) (Seed, bool) {
	if item.Count <= 0 && item.Leaves <= 0 {
		return Seed{}, false
	}
	for _, guid := range item.Guids {
		value, found := strings.CutPrefix(guid.ID, "tmdb://")
		identifier, err := strconv.Atoi(value)
		if found && err == nil && identifier > 0 {
			if kind == "show" {
				kind = "tv"
			}
			return Seed{kind, identifier, item.Viewed}, true
		}
	}
	return Seed{}, false
}

func (client library) load(ctx context.Context, serverID string, history bool) (any, error) {
	var sections struct{ MediaContainer struct{ Directory []section } }
	if err := client.read(ctx, client.Origin+"/library/sections", &sections); err != nil {
		return nil, err
	}
	arrivals := []metadata{}
	seeds := []Seed{}
	for _, source := range sections.MediaContainer.Directory {
		if !slices.Contains([]string{"movie", "show"}, source.Type) {
			continue
		}
		items, err := client.items(ctx, source, history)
		if err != nil {
			return nil, err
		}
		if !history {
			arrivals = append(arrivals, items...)
			continue
		}
		for _, item := range items {
			if recommendation, ok := watched(item, source.Type); ok {
				seeds = append(seeds, recommendation)
			}
		}
	}
	if history {
		sort.SliceStable(
			seeds,
			func(first, second int) bool { return seeds[first].viewed > seeds[second].viewed },
		)
		return seeds, nil
	}
	sort.Slice(arrivals, func(first, second int) bool {
		left, right := arrivals[first], arrivals[second]
		if left.AddedAt == right.AddedAt {
			return left.RatingKey < right.RatingKey
		}
		return left.AddedAt > right.AddedAt
	})
	return map[string]any{"server": serverID, "items": arrivals[:min(24, len(arrivals))]}, nil
}

func browse(connection addon.Connection, history bool) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		client := library{connection, plexHeaders(request)}
		ctx := request.Context()
		serverID, err := client.connect(ctx)
		if err != nil {
			response.WriteHeader(502)
			return
		}
		if err := client.authorize(ctx, serverID, request.Header.Get("X-Homelab-Library")); err != nil {
			response.WriteHeader(403)
			return
		}
		result, err := client.load(ctx, serverID, history)
		if err != nil {
			response.WriteHeader(502)
			return
		}
		response.Header().Set("Content-Type", "application/json")
		json.NewEncoder(response).Encode(result)
	}
}

// History returns only the authenticated viewer's watched titles. A missing
// library or an unavailable Plex server leaves request-based picks usable.
func History(connection addon.Connection, request *http.Request) []Seed {
	token := request.Header.Get("X-Homelab-Library")
	if token == "" || connection.LookupOrigin == nil {
		return nil
	}
	origin := connection.LookupOrigin("plex")
	if origin == "" {
		return nil
	}
	client := library{addon.Connection{Origin: origin, Transport: connection.Transport}, plexHeaders(request)}
	ctx := request.Context()
	identifier, err := client.connect(ctx)
	if err != nil || client.authorize(ctx, identifier, token) != nil {
		return nil
	}
	result, err := client.load(ctx, identifier, true)
	if err != nil {
		return nil
	}
	history, _ := result.([]Seed)
	return history
}
