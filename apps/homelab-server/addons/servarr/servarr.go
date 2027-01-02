// Package servarr holds what Sonarr and Radarr have in common. Both serve the same kind of API.
package servarr

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"regexp"
	"strconv"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// Client calls one product.
type Client struct {
	Product    string
	Connection addon.Connection
}

func (c Client) Name() string { return c.Product }

// Definition describes an addon that only adds a searcher to the media area.
func Definition(id, secret string, area *addon.Area, use func(addon.Connection)) addon.Definition {
	return addon.Definition{
		ID: id, Areas: []*addon.Area{area}, SecretEnv: secret,
		Configure: addon.Service(func(connection addon.Connection) []addon.Operation {
			use(connection)
			return nil
		}),
	}
}

func (c Client) Get(ctx context.Context, path string, query url.Values, target any) error {
	return c.call(ctx, http.MethodGet, path+"?"+query.Encode(), nil, target)
}

func (c Client) Post(ctx context.Context, path string, input, target any) error {
	body, err := json.Marshal(input)
	if err != nil {
		return err
	}
	return c.call(ctx, http.MethodPost, path, body, target)
}

func (c Client) call(ctx context.Context, method, path string, body []byte, target any) error {
	address := c.Connection.Origin + "/api/v3/" + path
	request, err := http.NewRequestWithContext(ctx, method, address, bytes.NewReader(body))
	if err != nil {
		return err
	}
	request.Header.Set("Accept", "application/json")
	request.Header.Set("X-Api-Key", c.Connection.Secret)
	if body != nil {
		request.Header.Set("Content-Type", "application/json")
	}
	response, err := c.Connection.Transport.RoundTrip(request)
	if err != nil {
		return media.ErrUnavailable
	}
	defer func() {
		if err := response.Body.Close(); err != nil {
			slog.WarnContext(ctx, "searcher response close failed")
		}
	}()
	switch {
	case response.StatusCode == http.StatusNotFound:
		return media.ErrChanged
	case response.StatusCode < 200 || response.StatusCode >= 300:
		return media.ErrUnavailable
	case target == nil:
		return nil
	}
	if json.NewDecoder(io.LimitReader(response.Body, 32<<20)).Decode(target) != nil {
		return media.ErrUnavailable
	}
	return nil
}

// command is a job that the product runs in the background.
type command struct {
	ID              int
	Status, Message string
}

// Start queues a command, such as a search, and returns its number.
func (c Client) Start(ctx context.Context, input any) (int, error) {
	var started command
	err := c.Post(ctx, "command", input, &started)
	return started.ID, err
}

// downloaded reads the last message of a search, such as "Season search completed. 2 reports downloaded."
// The API has no field for it. These messages aren't translated.
var downloaded = regexp.MustCompile(`(\d+) reports? downloaded`)

func (c Client) Progress(ctx context.Context, search int) (media.SearchProgress, error) {
	var current command
	if err := c.Get(ctx, "command/"+strconv.Itoa(search), nil, &current); err != nil {
		return media.SearchProgress{}, err
	}
	switch current.Status {
	case "queued", "started":
		return media.SearchProgress{Running: true}, nil
	case "completed":
		progress := media.SearchProgress{}
		if match := downloaded.FindStringSubmatch(current.Message); match != nil {
			if count, err := strconv.Atoi(match[1]); err == nil {
				progress.Found = &count
			}
		}
		return progress, nil
	default:
		return media.SearchProgress{Failed: true}, nil
	}
}
