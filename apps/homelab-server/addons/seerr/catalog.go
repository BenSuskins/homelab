package seerr

import (
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

var availabilityBadges = map[int]addon.Component{
	2: {Symbol: "clock", Label: "Queued", Tone: "accent"},
	3: {Symbol: "arrow.down", Label: "Downloading", Tone: "accent"},
	4: {Symbol: "circle.lefthalf.filled", Label: "Partly available", Tone: "accent"},
	5: {Symbol: "checkmark", Label: "Available", Tone: "positive"},
	6: {Symbol: "exclamationmark", Label: "Blocklisted", Tone: "negative"},
	7: {Symbol: "exclamationmark", Label: "Deleted", Tone: "negative"},
}

var requestBadges = map[int]addon.Component{
	1: {Symbol: "clock", Label: "Pending", Tone: "warning"},
	2: {Symbol: "checkmark.circle", Label: "Approved", Tone: "positive"},
	3: {Symbol: "exclamationmark", Label: "Declined", Tone: "negative"},
	4: {Symbol: "exclamationmark", Label: "Failed", Tone: "negative"},
	5: {Symbol: "checkmark", Label: "Completed", Tone: "positive"},
}

func cover(availability, status int, requested bool) *addon.Component {
	value, available := availabilityBadges[availability]
	if !available {
		value, available = requestBadges[status]
		if !available && !requested {
			return nil
		}
		if !available {
			value = addon.Component{Symbol: "clock", Label: "Requested", Tone: "warning"}
		}
		value = requestCover(value, status)
	}
	if value.Tone == "negative" {
		value.Label = "Needs attention"
	}
	return &value
}

func requestCover(value addon.Component, status int) addon.Component {
	if status == 2 {
		value.Tone = "accent"
	}
	return value
}

type identity struct {
	Kind string
	ID   int
}
type card struct {
	ID       int              `json:"id"`
	Kind     string           `json:"mediaType"`
	Title    string           `json:"title"`
	Overview string           `json:"overview,omitempty"`
	Poster   string           `json:"posterPath,omitempty"`
	Release  string           `json:"releaseDate,omitempty"`
	Badge    *addon.Component `json:"badge,omitempty"`
}

func (item card) key() identity { return identity{item.Kind, item.ID} }

type candidate struct {
	card
	Name, FirstAirDate string
	MediaInfo          *title
	ExternalIDs        struct{ TVDBID int }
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

// catalogCards leaves out the people that Seerr mixes into its results.
func catalogCards(results []candidate, kind string) []card {
	items := []card{}
	for _, entry := range results {
		if item := entry.ready(kind); item.Kind == "movie" || item.Kind == "tv" {
			items = append(items, item)
		}
	}
	return items
}
