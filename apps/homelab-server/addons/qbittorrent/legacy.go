package qbittorrent

import (
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"math"
	"net/http"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// legacy serves apps built before /v1/media. Delete this file and its view once
// every phone has a newer build.
type legacy struct{ downloads *media.Downloads }

func legacyRoutes(downloads *media.Downloads) []addon.Operation {
	routes := legacy{downloads}
	return []addon.Operation{
		{Pattern: "GET /v1/addons/qbittorrent/queue", Audience: addon.Members, Handle: routes.queue},
		{Pattern: "GET /v1/addons/qbittorrent/limits", Audience: addon.Members, Handle: routes.limits},
		{Pattern: "POST /v1/addons/qbittorrent/commands", Audience: addon.Members, Handle: routes.command},
	}
}

type legacyRow struct {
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

func (l legacy) queue(response http.ResponseWriter, request *http.Request) {
	items, err := l.downloads.List(request.Context())
	if err != nil {
		response.WriteHeader(http.StatusBadGateway)
		return
	}
	rows := make([]legacyRow, 0, len(items))
	for _, item := range items {
		rows = append(rows, legacyRow{
			ID: item.ID, Name: item.Name, Status: string(item.State), Stopped: item.Stopped,
			RetryTitle: item.RetryLabel(), Progress: item.Progress, Size: item.Size, Speed: item.Speed,
			ETA: int(item.Remaining.Seconds()), Priority: item.Position,
		})
	}
	writeLegacy(response, rows)
}

func (l legacy) limits(response http.ResponseWriter, request *http.Request) {
	speeds, err := l.downloads.Speeds(request.Context())
	if err != nil {
		response.WriteHeader(http.StatusBadGateway)
		return
	}
	writeLegacy(response, map[string]any{
		"turtle": speeds.Alternative, "download": speeds.Download,
		"upload": speeds.Upload, "maximumKiB": speeds.Maximum / 1024,
	})
}

type legacyCommand struct {
	Action    string          `json:"action"`
	Direction media.Direction `json:"direction"`
	All       bool            `json:"all"`
	ID        string          `json:"id"`
	Turtle    *bool           `json:"turtle"`
	KiB       *int            `json:"kib"`
}

func (l legacy) command(response http.ResponseWriter, request *http.Request) {
	var input legacyCommand
	decoder := json.NewDecoder(request.Body)
	decoder.DisallowUnknownFields()
	if decoder.Decode(&input) != nil || decoder.Decode(new(any)) != io.EOF {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	err := l.execute(request, input)
	switch {
	case err == nil:
		response.WriteHeader(http.StatusNoContent)
	case errors.Is(err, media.ErrSpeedModeChanged):
		response.WriteHeader(http.StatusConflict)
	case errors.Is(err, media.ErrInvalid):
		response.WriteHeader(http.StatusBadRequest)
	default:
		response.WriteHeader(http.StatusBadGateway)
	}
}

func (l legacy) execute(request *http.Request, input legacyCommand) error {
	ctx := request.Context()
	if input.Action == "setMode" || input.Action == "setLimit" {
		return l.setSpeed(request, input)
	}
	if input.Turtle != nil || input.KiB != nil || input.Direction != "" || input.All && input.ID != "" {
		return media.ErrInvalid
	}
	action := media.DownloadAction(input.Action)
	if input.Action == "deleteFiles" {
		action = media.RemoveWithFiles
	}
	if input.All {
		return l.downloads.ApplyToAll(ctx, action)
	}
	return l.downloads.Apply(ctx, action, input.ID)
}

func (l legacy) setSpeed(request *http.Request, input legacyCommand) error {
	ctx := request.Context()
	if input.ID != "" || input.All || input.Turtle == nil {
		return media.ErrInvalid
	}
	if input.Action == "setMode" {
		if input.Direction != "" || input.KiB != nil {
			return media.ErrInvalid
		}
		return l.downloads.UseAlternativeSpeeds(ctx, *input.Turtle)
	}
	if input.KiB == nil || *input.KiB < 0 || *input.KiB > math.MaxInt32/1024 {
		return media.ErrInvalid
	}
	return l.downloads.SetSpeed(ctx, *input.Turtle, input.Direction, *input.KiB*1024)
}

func writeLegacy(response http.ResponseWriter, value any) {
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(value); err != nil {
		slog.Error("Failed to write JSON response")
	}
}
