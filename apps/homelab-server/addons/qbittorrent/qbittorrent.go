package qbittorrent

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func Definition() addon.Definition {
	return addon.Definition{
		ID: "qbittorrent",
		Views: []addon.View{
			{Name: "downloads", Tab: "media"},
		},
		SecretEnv: "QBITTORRENT_API_KEY",
		Configure: addon.Service(operations),
	}
}

type client struct{ addon.Connection }

func operations(connection addon.Connection) []addon.Operation {
	provider := client{connection}
	return []addon.Operation{
		{Pattern: "GET /v1/addons/qbittorrent/queue", Audience: addon.Members, Handle: provider.queue},
		{Pattern: "GET /v1/addons/qbittorrent/limits", Audience: addon.Members, Handle: provider.limits},
		{Pattern: "POST /v1/addons/qbittorrent/commands", Audience: addon.Members, Handle: provider.command},
	}
}

var (
	errModeChanged = errors.New("speed profile changed")
	errInput       = errors.New("invalid queue command")
	errUpstream    = errors.New("qBittorrent unavailable")
)

func (provider client) call(ctx context.Context, path string, fields url.Values) ([]byte, error) {
	method := http.MethodGet
	if fields != nil {
		method = http.MethodPost
	}
	request, err := http.NewRequestWithContext(
		ctx,
		method,
		provider.Origin+"/api/v2/"+path,
		strings.NewReader(fields.Encode()),
	)
	if err != nil {
		return nil, err
	}
	request.Header.Set("Origin", provider.Origin)
	request.Header.Set("X-API-Key", provider.Secret)
	if fields != nil {
		request.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	}
	result, err := provider.Transport.RoundTrip(request)
	if err != nil {
		return nil, err
	}
	defer func() {
		if err := result.Body.Close(); err != nil {
			slog.Error("Failed to close connection")
		}
	}()
	if result.StatusCode != http.StatusOK || strings.HasPrefix(result.Header.Get("Content-Type"), "text/html") {
		return nil, errUpstream
	}
	return io.ReadAll(io.LimitReader(result.Body, 16<<20))
}

type command struct {
	Action    string `json:"action"`
	Direction string `json:"direction"`
	All       bool   `json:"all"`
	ID        string `json:"id"`
	Turtle    *bool  `json:"turtle"`
	KiB       *int   `json:"kib"`
}

func (provider client) command(response http.ResponseWriter, request *http.Request) {
	var input command
	decoder := json.NewDecoder(request.Body)
	decoder.DisallowUnknownFields()
	if decoder.Decode(&input) != nil || decoder.Decode(new(any)) != io.EOF {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	err := provider.execute(request.Context(), input)
	switch {
	case err == nil:
		response.WriteHeader(http.StatusNoContent)
	case errors.Is(err, errModeChanged):
		response.WriteHeader(http.StatusConflict)
	case errors.Is(err, errInput):
		response.WriteHeader(http.StatusBadRequest)
	default:
		response.WriteHeader(http.StatusBadGateway)
	}
}

func (provider client) execute(ctx context.Context, input command) error {
	if input.Action == "setMode" || input.Action == "setLimit" {
		if input.ID != "" || input.All || input.Turtle == nil {
			return errInput
		}
		return provider.setLimit(ctx, input)
	}
	if input.Turtle != nil || input.KiB != nil || input.Direction != "" {
		return errInput
	}
	if input.All {
		if input.ID != "" || (input.Action != "pause" && input.Action != "resume") {
			return errInput
		}
		return provider.changeQueue(ctx, input.Action, "all")
	}
	if len(input.ID) != 40 && len(input.ID) != 64 {
		return errInput
	}
	if _, err := hex.DecodeString(input.ID); err != nil {
		return errInput
	}
	return provider.executeTorrent(ctx, input)
}

func (provider client) executeTorrent(ctx context.Context, input command) error {
	switch input.Action {
	case "pause", "resume":
		return provider.changeQueue(ctx, input.Action, input.ID)
	case "remove", "deleteFiles":
		_, err := provider.call(
			ctx,
			"torrents/delete",
			url.Values{
				"hashes":      {input.ID},
				"deleteFiles": {strconv.FormatBool(input.Action == "deleteFiles")},
			},
		)
		return err
	case "retry":
		items, err := provider.torrents(ctx)
		if err != nil {
			return err
		}
		for _, item := range items {
			if item.Hash == input.ID {
				return provider.retry(ctx, item)
			}
		}
	}
	return errInput
}

func (provider client) changeQueue(ctx context.Context, operation, hash string) error {
	data, err := provider.call(ctx, "app/version", nil)
	if err != nil {
		return err
	}
	major, _, _ := strings.Cut(strings.TrimPrefix(strings.TrimSpace(string(data)), "v"), ".")
	version, err := strconv.Atoi(major)
	if err != nil {
		return errUpstream
	}
	if version >= 5 {
		if operation == "pause" {
			operation = "stop"
		} else {
			operation = "start"
		}
	}
	_, err = provider.call(ctx, "torrents/"+operation, url.Values{"hashes": {hash}})
	return err
}
