package plex

import (
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"net/url"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func SignIn(connection addon.Connection, id string) []addon.Operation {
	base := "/v1/addons/" + id + "/login"
	return []addon.Operation{
		{Pattern: "POST " + base, Audience: addon.Members, Handle: login(connection, false)},
		{Pattern: "GET " + base + "/{id}", Audience: addon.Members, Handle: login(connection, true)},
	}
}

type plexPIN struct {
	ID              int
	Code, AuthToken string
	Expires         int `json:"expires_in"`
}

func login(connection addon.Connection, poll bool) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		outbound, identifier, err := pinRequest(request, poll)
		if err != nil {
			response.WriteHeader(400)
			return
		}
		outbound.Header = plexHeaders(request)
		result, err := connection.Transport.RoundTrip(outbound)
		if err != nil {
			response.WriteHeader(502)
			return
		}
		defer func() {
			if err := result.Body.Close(); err != nil {
				slog.Error("Failed to close connection")
			}
		}()
		var pin plexPIN
		if result.StatusCode/100 != 2 || json.NewDecoder(result.Body).Decode(&pin) != nil {
			response.WriteHeader(502)
			return
		}
		response.Header().Set("Content-Type", "application/json")
		if poll {
			if err := json.NewEncoder(response).Encode(map[string]string{"token": pin.AuthToken}); err != nil {
				slog.Error("Failed to write JSON response")
			}
			return
		}
		writeGrant(response, identifier, pin)
	}
}

func pinRequest(request *http.Request, poll bool) (*http.Request, string, error) {
	identifier := request.Header.Get("X-Homelab-Device")
	if identifier == "" {
		return nil, "", errors.New("missing device identifier")
	}
	path := "/api/v2/pins?strong=true"
	if poll {
		path = upstream.NumericPath(request, "/api/v2/pins/{id}")
	}
	if path == "" {
		return nil, "", errors.New("invalid pin identifier")
	}
	outbound, err := http.NewRequestWithContext(request.Context(), request.Method, "https://plex.tv"+path, nil)
	return outbound, identifier, err
}

func writeGrant(response http.ResponseWriter, identifier string, pin plexPIN) {
	if pin.ID <= 0 || pin.Code == "" {
		response.WriteHeader(502)
		return
	}
	if pin.Expires <= 0 {
		pin.Expires = 300
	}
	params := url.Values{
		"clientID":                 {identifier},
		"code":                     {pin.Code},
		"context[device][product]": {"Homelab iOS"},
	}
	if err := json.NewEncoder(response).Encode(map[string]any{
		"id": pin.ID, "authorizationURL": "https://app.plex.tv/auth#?" + params.Encode(),
		"expiresAt": time.Now().Unix() + int64(pin.Expires),
	}); err != nil {
		slog.Error("Failed to write JSON response")
	}
}
