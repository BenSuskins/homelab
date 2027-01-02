package plex

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/url"
	"strconv"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

// defaultGrantLife applies when Plex doesn't say how long a code lasts.
const defaultGrantLife = 300 * time.Second

// Accounts signs people in with their Plex account. Seerr accepts the same grant,
// so it works without a configured Plex server.
type Accounts struct{ Transport http.RoundTripper }

func (a Accounts) Name() string { return productName }

type plexPIN struct {
	ID              int
	Code, AuthToken string
	Expires         int `json:"expires_in"`
}

func (a Accounts) Begin(ctx context.Context, device string) (media.Grant, error) {
	pin, err := a.pin(ctx, http.MethodPost, "?strong=true", device)
	if err != nil {
		return media.Grant{}, err
	}
	if pin.ID <= 0 || pin.Code == "" {
		return media.Grant{}, media.ErrUnavailable
	}
	life := time.Duration(pin.Expires) * time.Second
	if life <= 0 {
		life = defaultGrantLife
	}
	params := url.Values{
		"clientID":                 {device},
		"code":                     {pin.Code},
		"context[device][product]": {"Homelab iOS"},
	}
	return media.Grant{
		ID: pin.ID, URL: "https://app.plex.tv/auth#?" + params.Encode(), Expires: time.Now().Add(life),
	}, nil
}

func (a Accounts) Token(ctx context.Context, device string, grant int) (string, error) {
	pin, err := a.pin(ctx, http.MethodGet, "/"+strconv.Itoa(grant), device)
	return pin.AuthToken, err
}

func (a Accounts) pin(ctx context.Context, method, suffix, device string) (plexPIN, error) {
	var pin plexPIN
	if device == "" {
		return pin, media.ErrInvalid
	}
	outbound, err := http.NewRequestWithContext(ctx, method, "https://plex.tv/api/v2/pins"+suffix, nil)
	if err != nil {
		return pin, media.ErrInvalid
	}
	outbound.Header = plexHeaders(device)
	result, err := a.Transport.RoundTrip(outbound)
	if err != nil {
		return pin, media.ErrUnavailable
	}
	defer func() {
		if err := result.Body.Close(); err != nil {
			slog.ErrorContext(ctx, "failed to close connection")
		}
	}()
	// Plex forgets a code once it expires.
	if method == http.MethodGet && result.StatusCode == http.StatusNotFound {
		return pin, media.ErrExpired
	}
	if result.StatusCode/100 != 2 || json.NewDecoder(result.Body).Decode(&pin) != nil {
		return pin, media.ErrUnavailable
	}
	return pin, nil
}
