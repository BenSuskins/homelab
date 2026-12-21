package seerr

import (
	"net/http"
	"net/url"
	"strings"
	"unicode"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"golang.org/x/text/unicode/norm"
)

type badge struct {
	Symbol string `json:"symbol"`
	Label  string `json:"label"`
	Tone   string `json:"tone"`
}

var availabilityBadges = map[int]badge{
	2: {"clock", "Queued", "accent"}, 3: {"arrow.down", "Downloading", "accent"},
	4: {"circle.lefthalf.filled", "Partly available", "accent"}, 5: {"checkmark", "Available", "positive"},
	6: {"exclamationmark", "Blocklisted", "negative"}, 7: {"exclamationmark", "Deleted", "negative"},
}
var requestBadges = map[int]badge{
	1: {"clock", "Pending", "warning"}, 2: {"checkmark.circle", "Approved", "positive"},
	3: {"exclamationmark", "Declined", "negative"}, 4: {"exclamationmark", "Failed", "negative"},
	5: {"checkmark", "Completed", "positive"},
}

func cover(availability, status int, requested bool) *badge {
	value, ok := availabilityBadges[availability]
	if !ok {
		value, ok = requestBadges[status]
		if !ok {
			if !requested {
				return nil
			}
			value = badge{"clock", "Requested", "warning"}
		}
		if status == 2 {
			value.Tone = "accent"
		}
	}
	if value.Tone == "negative" {
		value.Label = "Needs attention"
	}
	return &value
}

type identity struct {
	Kind string
	ID   int
}
type card struct {
	ID       int    `json:"id"`
	Kind     string `json:"mediaType"`
	Title    string `json:"title"`
	Overview string `json:"overview,omitempty"`
	Poster   string `json:"posterPath,omitempty"`
	Release  string `json:"releaseDate,omitempty"`
	Badge    *badge `json:"badge,omitempty"`
}

func (item card) key() identity { return identity{item.Kind, item.ID} }

type candidate struct {
	card
	Name, FirstAirDate string
	MediaInfo          *title
	VoteAverage        float64
	VoteCount          int
}

func (item candidate) ready(kind string) card {
	result := item.card
	if kind != "" {
		result.Kind = kind
	}
	if result.Title == "" {
		result.Title = item.Name
	}
	if result.Release == "" {
		result.Release = item.FirstAirDate
	}
	if info := item.MediaInfo; info != nil {
		status := 0
		for _, summary := range info.Requests {
			if priority(summary.Status) < priority(status) {
				status = summary.Status
			}
		}
		result.Badge = cover(info.Status, status, len(info.Requests) > 0)
	}
	return result
}
func priority(status int) int {
	for rank, value := range []int{1, 2, 5, 4, 3} {
		if status == value {
			return rank
		}
	}
	return 5
}

type catalogPage struct {
	Results    []candidate
	TotalPages int
}

func normalized(name string) string {
	return strings.Map(func(letter rune) rune {
		if unicode.Is(unicode.Mn, letter) {
			return -1
		}
		return unicode.ToLower(letter)
	}, norm.NFD.String(strings.TrimSpace(name)))
}
func (provider client) catalog(path string) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		route := upstream.NumericPath(request, path)
		if route == "" {
			response.WriteHeader(400)
			return
		}
		query := upstream.Params(request, "query", "page", "timeWindow", "mediaType")
		kind := ""
		switch {
		case strings.HasPrefix(route, "discover/movies"):
			kind = "movie"
		case strings.HasPrefix(route, "discover/tv"):
			kind = "tv"
		case route == "discover/trending":
			kind = query.Get("mediaType")
		}
		match := route == "match"
		if match {
			route = "search"
			query = url.Values{"query": {request.URL.Query().Get("title")}}
		}
		var page catalogPage
		if !provider.call(response, request, "GET", route+"?"+query.Encode(), nil, &page) {
			return
		}
		items := []card{}
		for _, entry := range page.Results {
			item := entry.ready(kind)
			if item.Kind != "movie" && item.Kind != "tv" {
				continue
			}
			if match {
				if (request.URL.Query().Has("series")) != (item.Kind == "tv") ||
					normalized(item.Title) != normalized(query.Get("query")) {
					continue
				}
				items = append(items, item)
				break
			}
			items = append(items, item)
		}
		send(response, map[string]any{"results": items, "totalPages": page.TotalPages})
	}
}

type discoveryRow struct {
	Source string `json:"source"`
	Kind   string `json:"kind"`
	Title  string `json:"title"`
}

var discovery = []discoveryRow{
	{"popular", "movie", "Popular movies"},
	{"popular", "tv", "Popular TV shows"},
	{"trending", "movie", "Trending movies"},
	{"trending", "tv", "Trending TV shows"},
	{"upcoming", "movie", "Upcoming movies"},
	{"upcoming", "tv", "Upcoming TV shows"},
	{"genres", "movie", "Movie genres"},
	{"genres", "tv", "TV genres"},
}
