package seerr

import (
	"math"
	"regexp"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

type queueItem struct {
	Episode                      struct{ SeasonNumber *int }
	DownloadID, Status, TimeLeft string
	Size, SizeLeft               *float64
}

type transfer struct {
	Label     string   `json:"label"`
	Stage     string   `json:"stage"`
	Fraction  *float64 `json:"fraction,omitempty"`
	Remaining string   `json:"remaining,omitempty"`
}

type mediaRequest struct {
	ID          int    `json:"id"`
	Status      int    `json:"status"`
	Is4K        *bool  `json:"is4k,omitempty"`
	Type        string `json:"type,omitempty"`
	ServerID    *int   `json:"serverId,omitempty"`
	ProfileID   *int   `json:"profileId,omitempty"`
	RequestedBy *struct {
		ID int `json:"id"`
	} `json:"requestedBy,omitempty"`
	Seasons         []season          `json:"seasons"`
	Cover           *addon.Component  `json:"badge"`
	Badges          []addon.Component `json:"badges"`
	Subtitle        string            `json:"subtitle,omitempty"`
	Media           *title            `json:"media,omitempty"`
	Category        string            `json:"category"`
	Transfer        *transfer         `json:"transfer,omitempty"`
	LibraryReadings map[string]string `json:"libraryReadings,omitempty"`
}

type title struct {
	ID         *int   `json:"id,omitempty"`
	TMDB       *int   `json:"tmdbId,omitempty"`
	TVDB       *int   `json:"tvdbId,omitempty"`
	Title      string `json:"title,omitempty"`
	Name       string `json:"name,omitempty"`
	Type       string `json:"mediaType,omitempty"`
	Status     int    `json:"status,omitempty"`
	Status4K   int    `json:"status4k,omitempty"`
	Service    *int   `json:"serviceId,omitempty"`
	Service4K  *int   `json:"serviceId4k,omitempty"`
	External   *int   `json:"externalServiceId,omitempty"`
	External4K *int   `json:"externalServiceId4k,omitempty"`
	Requests   []struct {
		ID     int   `json:"id"`
		Is4K   *bool `json:"is4k,omitempty"`
		Status int   `json:"status,omitempty"`
	} `json:"requests,omitempty"`
	DownloadStatus   []queueItem `json:"downloadStatus,omitempty"`
	DownloadStatus4K []queueItem `json:"downloadStatus4k,omitempty"`
}

func (source *mediaRequest) prepare() string {
	var availability int
	var queue []queueItem
	if source.Media != nil {
		availability, queue = source.Media.Status, source.Media.DownloadStatus
		if source.Is4K != nil && *source.Is4K {
			availability, queue = source.Media.Status4K, source.Media.DownloadStatus4K
		}
		source.Media.DownloadStatus = nil
		source.Media.DownloadStatus4K = nil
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
	approval, ok := requestBadges[source.Status]
	if !ok {
		approval = addon.Component{Symbol: "clock", Label: "Request status unknown", Tone: "warning"}
	}
	source.Badges = []addon.Component{approval}
	if source.Transfer == nil || availability == 4 {
		state, ok := availabilityBadges[availability]
		if !ok {
			state = addon.Component{Symbol: "clock", Label: "Availability unknown", Tone: "secondary"}
		}
		if availability == 2 {
			state.Tone = "secondary"
		}
		source.Badges = append(source.Badges, state)
	}
	source.Cover = cover(availability, source.Status, true)
	if source.Transfer != nil {
		source.decorateTransfer()
	}
}

func (source *mediaRequest) decorateTransfer() {
	current := source.Transfer
	symbol := map[string]string{"Download failed": "exclamationmark", "Downloaded": "arrow.down.to.line", "Paused": "pause.fill", "Downloading": "arrow.down"}[current.Stage]
	if symbol == "" {
		symbol = "clock"
	}
	source.Cover = &addon.Component{Symbol: symbol, Label: current.Stage, Tone: "progress"}
	if current.Stage == "Download failed" {
		source.Cover.Tone = "negative"
	}
	current.Label = current.Stage
	if current.Fraction != nil {
		current.Label += " · " + strconv.Itoa(int(*current.Fraction*100)) + "%"
	}
	if current.Remaining != "" {
		current.Label += " · " + current.Remaining + " left"
	}
	source.Subtitle = current.Label
	if source.ultra() {
		source.Subtitle = "4K · " + source.Subtitle
	}
}
