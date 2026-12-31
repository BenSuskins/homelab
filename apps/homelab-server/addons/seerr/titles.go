package seerr

import (
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

var availabilityBadges = map[int]media.Badge{
	2: {Symbol: "clock", Label: "Queued", Tone: "accent"},
	3: {Symbol: "arrow.down", Label: "Downloading", Tone: "accent"},
	4: {Symbol: "circle.lefthalf.filled", Label: "Partly available", Tone: "accent"},
	5: {Symbol: "checkmark", Label: "Available", Tone: "positive"},
	6: {Symbol: "exclamationmark", Label: "Blocklisted", Tone: "negative"},
	7: {Symbol: "exclamationmark", Label: "Deleted", Tone: "negative"},
}

var requestBadges = map[int]media.Badge{
	1: {Symbol: "clock", Label: "Pending", Tone: "warning"},
	2: {Symbol: "checkmark.circle", Label: "Approved", Tone: "positive"},
	3: {Symbol: "exclamationmark", Label: "Declined", Tone: "negative"},
	4: {Symbol: "exclamationmark", Label: "Failed", Tone: "negative"},
	5: {Symbol: "checkmark", Label: "Completed", Tone: "positive"},
}

func cover(availability, status int, requested bool) *media.Badge {
	value, available := availabilityBadges[availability]
	if !available {
		value, available = requestBadges[status]
		if !available && !requested {
			return nil
		}
		if !available {
			value = media.Badge{Symbol: "clock", Label: "Requested", Tone: "warning"}
		}
		value = requestCover(value, status)
	}
	if value.Tone == "negative" {
		value.Label = "Needs attention"
	}
	return &value
}

func requestCover(value media.Badge, status int) media.Badge {
	if status == 2 {
		value.Tone = "accent"
	}
	return value
}

// candidate is a title in the way that Seerr lists it.
type candidate struct {
	ID                        int
	Kind                      string `json:"mediaType"`
	Title, Name               string
	Overview                  string
	Poster                    string `json:"posterPath"`
	ReleaseDate, FirstAirDate string
	MediaInfo                 *title
	ExternalIDs               struct{ TVDBID int }
	VoteAverage               float64
	VoteCount                 int
}

// title converts a candidate. Seerr leaves out the kind where a list holds only one.
func (item candidate) title(kind media.Kind) media.Title {
	if kind == "" {
		kind = media.Kind(item.Kind)
	}
	result := media.Title{
		TitleID: media.TitleID{Kind: kind, ID: item.ID}, TVDB: item.ExternalIDs.TVDBID,
		Name: firstName(item.Title, item.Name), Overview: item.Overview, Poster: item.Poster,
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

// firstName picks between the fields that Seerr uses for a film's name and a series'.
func firstName(title, name string) string {
	if title != "" {
		return title
	}
	return name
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

// titles leaves out the people that Seerr mixes into its results.
func (page catalogPage) titles(kind media.Kind) []media.Title {
	titles := []media.Title{}
	for _, entry := range page.Results {
		if item := entry.title(kind); item.Kind == media.Movie || item.Kind == media.Series {
			titles = append(titles, item)
		}
	}
	return titles
}
