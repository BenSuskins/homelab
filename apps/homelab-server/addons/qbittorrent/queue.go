package qbittorrent

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/url"
	"sort"
	"strings"
)

type torrent struct {
	Hash, Name, State string
	Progress          float64
	DLSpeed, Size     int64
	ETA, Priority     int
}

type download struct {
	ID         string  `json:"id"`
	Name       string  `json:"name"`
	Status     string  `json:"status"`
	Stopped    bool    `json:"stopped"`
	RetryTitle string  `json:"retryTitle,omitempty"`
	Progress   float64 `json:"progress"`
	Size       int64   `json:"size"`
	Speed      *int64  `json:"speed,omitempty"`
	ETA        int     `json:"eta,omitempty"`
	Priority   int     `json:"priority,omitempty"`
}

func (item torrent) summary() download {
	row := download{ID: item.Hash, Name: item.Name, Size: item.Size, Progress: item.Progress}
	row.Stopped = strings.HasPrefix(item.State, "paused") || strings.HasPrefix(item.State, "stopped")
	if item.Priority > 0 {
		row.Priority = item.Priority
	}
	if !row.Stopped && item.Progress < 1 {
		row.Speed = &item.DLSpeed
		if item.ETA > 0 && item.ETA < 8640000 {
			row.ETA = item.ETA
		}
	}
	switch item.State {
	case "error":
		row.Status = "Error"
		row.RetryTitle = "Recheck files"
	case "missingFiles":
		row.Status = "Missing files"
		row.RetryTitle = "Recheck files"
	case "stalledDL":
		row.Status = "Stalled"
		row.RetryTitle = "Retry tracker"
	case "queuedDL", "queuedUP":
		row.Status = "Queued"
	case "checkingDL", "checkingUP", "checkingResumeData":
		row.Status = "Checking"
	case "metaDL", "forcedMetaDL":
		row.Status = "Getting metadata"
	case "moving":
		row.Status = "Moving"
	default:
		switch {
		case row.Stopped:
			row.Status = "Paused"
		case item.Progress >= 1:
			row.Status = "Downloaded"
		default:
			row.Status = "Downloading"
		}
	}
	return row
}

func (provider client) torrents(ctx context.Context) ([]torrent, error) {
	data, err := provider.call(ctx, "torrents/info", nil)
	if err != nil {
		return nil, err
	}
	var items []torrent
	if json.Unmarshal(data, &items) != nil || items == nil {
		return nil, errUpstream
	}
	return items, nil
}

func (provider client) queue(response http.ResponseWriter, request *http.Request) {
	items, err := provider.torrents(request.Context())
	if err != nil {
		response.WriteHeader(http.StatusBadGateway)
		return
	}
	sort.SliceStable(items, func(first, second int) bool {
		left, right := items[first], items[second]
		if (left.Progress >= 1) != (right.Progress >= 1) {
			return left.Progress < 1
		}
		if left.Priority != right.Priority {
			return left.Priority < right.Priority
		}
		return left.Name < right.Name
	})
	rows := make([]download, 0, len(items))
	for _, item := range items {
		rows = append(rows, item.summary())
	}
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(rows); err != nil {
		slog.Error("Failed to write JSON response")
	}
}

func (provider client) retry(ctx context.Context, item torrent) error {
	operation := "recheck"
	switch item.State {
	case "stalledDL":
		operation = "reannounce"
	case "error", "missingFiles":
	default:
		return errInput
	}
	_, err := provider.call(ctx, "torrents/"+operation, url.Values{"hashes": {item.Hash}})
	return err
}
