// Package qbittorrent adapts qBittorrent to the media download port.
package qbittorrent

import (
	"context"
	"encoding/hex"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

const name = "qBittorrent"

// Routes offers a download client to the app. It receives the product's display name.
type Routes func(name string, downloads *media.Downloads) []addon.Operation

func Definition(routes Routes) addon.Definition {
	return addon.Definition{
		ID: "qbittorrent",
		Views: []addon.View{
			{Area: "media", Name: "downloads", Tab: "media"},
			// For apps that predate the media routes. See legacy.go.
			{Name: "downloads", Tab: "media"},
		},
		SecretEnv: "QBITTORRENT_API_KEY",
		Configure: addon.Service(func(connection addon.Connection) []addon.Operation {
			downloads := media.NewDownloads(&client{connection})
			return append(routes(name, downloads), legacyRoutes(downloads)...)
		}),
	}
}

type client struct{ addon.Connection }

var errUpstream = errors.New("qBittorrent unavailable")

func (c *client) call(ctx context.Context, path string, fields url.Values) ([]byte, error) {
	method := http.MethodGet
	if fields != nil {
		method = http.MethodPost
	}
	request, err := http.NewRequestWithContext(
		ctx,
		method,
		c.Origin+"/api/v2/"+path,
		strings.NewReader(fields.Encode()),
	)
	if err != nil {
		return nil, err
	}
	request.Header.Set("Origin", c.Origin)
	request.Header.Set("X-API-Key", c.Secret)
	if fields != nil {
		request.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	}
	result, err := c.Transport.RoundTrip(request)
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

// Apply rejects anything but a torrent hash, because qBittorrent treats "all" as every torrent.
func (c *client) Apply(ctx context.Context, action media.DownloadAction, hash string) error {
	if len(hash) != 40 && len(hash) != 64 {
		return media.ErrInvalid
	}
	if _, err := hex.DecodeString(hash); err != nil {
		return media.ErrInvalid
	}
	switch action {
	case media.Pause, media.Resume:
		return c.changeQueue(ctx, action, hash)
	case media.Retry:
		return c.retry(ctx, hash)
	case media.Remove, media.RemoveWithFiles:
		_, err := c.call(ctx, "torrents/delete", url.Values{
			"hashes":      {hash},
			"deleteFiles": {strconv.FormatBool(action == media.RemoveWithFiles)},
		})
		return err
	default:
		return media.ErrInvalid
	}
}

func (c *client) ApplyToAll(ctx context.Context, action media.DownloadAction) error {
	return c.changeQueue(ctx, action, "all")
}

func (c *client) changeQueue(ctx context.Context, action media.DownloadAction, hash string) error {
	data, err := c.call(ctx, "app/version", nil)
	if err != nil {
		return err
	}
	major, _, _ := strings.Cut(strings.TrimPrefix(strings.TrimSpace(string(data)), "v"), ".")
	version, err := strconv.Atoi(major)
	if err != nil {
		return errUpstream
	}
	operation := string(action)
	// Version 5 renamed both operations.
	if version >= 5 {
		operation = "start"
		if action == media.Pause {
			operation = "stop"
		}
	}
	_, err = c.call(ctx, "torrents/"+operation, url.Values{"hashes": {hash}})
	return err
}
