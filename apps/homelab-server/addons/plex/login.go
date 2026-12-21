package plex

import (
	"encoding/json"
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

func login(connection addon.Connection, poll bool) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		identifier := request.Header.Get("X-Homelab-Device")
		if identifier == "" {
			response.WriteHeader(400)
			return
		}
		path := "/api/v2/pins?strong=true"
		if poll {
			path = upstream.NumericPath(request, "/api/v2/pins/{id}")
		}
		if path == "" {
			response.WriteHeader(400)
			return
		}
		outbound, err := http.NewRequestWithContext(
			request.Context(),
			request.Method,
			"https://plex.tv"+path,
			nil,
		)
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
		defer result.Body.Close()
		var pin struct {
			ID              int
			Code, AuthToken string
			Expires         int `json:"expires_in"`
		}
		if result.StatusCode/100 != 2 || json.NewDecoder(result.Body).Decode(&pin) != nil {
			response.WriteHeader(502)
			return
		}
		response.Header().Set("Content-Type", "application/json")
		if poll {
			json.NewEncoder(response).Encode(map[string]string{"token": pin.AuthToken})
			return
		}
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
		json.NewEncoder(response).Encode(map[string]any{
			"id": pin.ID, "authorizationURL": "https://app.plex.tv/auth#?" + params.Encode(),
			"expiresAt": time.Now().Unix() + int64(pin.Expires),
		})
	}
}
