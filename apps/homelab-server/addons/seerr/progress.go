package seerr

import (
	"math"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

type queueItem struct {
	Episode                      struct{ SeasonNumber *int }
	DownloadID, Status, TimeLeft string
	Size, SizeLeft               *float64
}

type transfer struct {
	Stage     string
	Fraction  *float64
	Remaining string
}

type mediaRequest struct {
	ID, Status          int
	Is4K                *bool
	Type                string
	ServerID, ProfileID *int
	RequestedBy         *struct{ ID int }
	Seasons             []season
	Media               *title

	// The rest is worked out from the fields above.
	Cover           *media.Badge      `json:"-"`
	Category        string            `json:"-"`
	Transfer        *transfer         `json:"-"`
	LibraryReadings map[string]string `json:"-"`
}

type title struct {
	ID               *int
	TMDB             *int `json:"tmdbId"`
	Title, Name      string
	Type             string `json:"mediaType"`
	Status, Status4K int
	Service          *int `json:"serviceId"`
	Service4K        *int `json:"serviceId4k"`
	External         *int `json:"externalServiceId"`
	External4K       *int `json:"externalServiceId4k"`
	// URL opens the title in the library's own app. AddedAt is when it got there.
	URL      string `json:"mediaUrl"`
	URL4K    string `json:"mediaUrl4k"`
	AddedAt  string `json:"mediaAddedAt"`
	Requests []struct {
		ID     int
		Is4K   *bool
		Status int
	}
	DownloadStatus, DownloadStatus4K []queueItem
}

func (source *mediaRequest) prepare() string {
	var availability int
	var queue []queueItem
	if source.Media != nil {
		availability, queue = source.Media.Status, source.Media.DownloadStatus
		if source.Is4K != nil && *source.Is4K {
			availability, queue = source.Media.Status4K, source.Media.DownloadStatus4K
		}
	}
	var current *transfer
	if source.Status == 2 && availability != 5 && availability != 6 && availability != 7 {
		current = progress(source.selected(queue))
	}
	category := requestCategory(source.Status, availability, current)
	source.LibraryReadings = libraryReadings(queue, availability, current)
	source.Category = category
	source.Transfer = current
	source.decorate(availability)
	return category
}

func requestCategory(status, availability int, current *transfer) string {
	switch {
	case status == 3 || status == 4 || availability == 6 || availability == 7:
		return "issue"
	case status == 1:
		return "pending"
	case status == 5 || availability == 5:
		return "ready"
	case current != nil && current.Stage == "Download failed":
		return "issue"
	case current != nil && current.Stage == "Downloading":
		return "downloading"
	case status == 2 || availability >= 2 && availability <= 7:
		return "processing"
	}
	return "unknown"
}

func libraryReadings(queue []queueItem, availability int, current *transfer) map[string]string {
	readings := map[string]string{}
	for _, entry := range queue {
		if entry.DownloadID == "" {
			continue
		}
		label := ""
		switch {
		case strings.EqualFold(entry.Status, "failed"):
			label = "Seerr reported a failure"
		case availability == 5:
			label = "Available in library"
		case strings.EqualFold(entry.Status, "completed"):
			label = "Waiting for library import"
		case current != nil:
			label = current.Stage
		}
		if label != "" {
			readings[strings.ToLower(entry.DownloadID)] = label
		}
	}
	return readings
}

func (source mediaRequest) selected(queue []queueItem) []queueItem {
	seasons := map[int]bool{}
	for _, season := range source.Seasons {
		seasons[season.Number] = true
	}
	seen := map[string]bool{}
	var selected []queueItem
	for _, entry := range queue {
		number := entry.Episode.SeasonNumber
		if len(seasons) > 0 && (number == nil || !seasons[*number]) {
			continue
		}
		if entry.DownloadID != "" && seen[entry.DownloadID] {
			continue
		}
		seen[entry.DownloadID] = true
		selected = append(selected, entry)
	}
	return selected
}

var durationFormat = regexp.MustCompile(`^([0-9]+\.)?[0-9]+:[0-5][0-9]:[0-5][0-9]$`)

func progress(items []queueItem) *transfer {
	if len(items) == 0 {
		return nil
	}
	states := map[string]bool{}
	for _, entry := range items {
		states[strings.ToLower(entry.Status)] = true
	}
	result := &transfer{Stage: "Processing"}
	switch {
	case states["failed"]:
		result.Stage = "Download failed"
	case states["downloading"]:
		result.Stage = "Downloading"
	case len(states) == 1 && states["paused"]:
		result.Stage = "Paused"
	case len(states) == 1 && states["queued"]:
		result.Stage = "Queued"
	case len(states) == 1 && states["completed"]:
		result.Stage = "Downloaded"
	}
	var total, left float64
	for _, entry := range items {
		if entry.Size == nil || entry.SizeLeft == nil || *entry.Size <= 0 || *entry.SizeLeft < 0 ||
			*entry.SizeLeft > *entry.Size {
			return result
		}
		total += *entry.Size
		left += *entry.SizeLeft
	}
	if math.IsInf(total, 0) {
		return result
	}
	fraction := (total - left) / total
	result.Fraction = &fraction
	if len(items) == 1 && left > 0 && states["downloading"] && durationFormat.MatchString(items[0].TimeLeft) {
		result.Remaining = items[0].TimeLeft
	}
	return result
}

func (source *mediaRequest) decorate(availability int) {
	source.Cover = cover(availability, source.Status, true)
	if source.Transfer == nil {
		return
	}
	symbol := map[string]string{
		"Download failed": "exclamationmark", "Downloaded": "arrow.down.to.line",
		"Paused": "pause.fill", "Downloading": "arrow.down",
	}[source.Transfer.Stage]
	if symbol == "" {
		symbol = "clock"
	}
	source.Cover = &media.Badge{Symbol: symbol, Label: source.Transfer.Stage, Tone: "progress"}
	if source.Transfer.Stage == "Download failed" {
		source.Cover.Tone = "negative"
	}
}

// remaining reads "[days.]hours:minutes:seconds". It is zero for anything else.
func remaining(text string) time.Duration {
	if !durationFormat.MatchString(text) {
		return 0
	}
	days, clock, found := strings.Cut(text, ".")
	if !found {
		days, clock = "0", text
	}
	var total time.Duration
	for index, part := range append([]string{days}, strings.Split(clock, ":")...) {
		value, err := strconv.Atoi(part)
		if err != nil {
			return 0
		}
		total += time.Duration(value) * []time.Duration{24 * time.Hour, time.Hour, time.Minute, time.Second}[index]
	}
	return total
}
