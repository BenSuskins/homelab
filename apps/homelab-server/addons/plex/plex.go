package plex

import (
	"net/http"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func Definition(history *History) addon.Definition {
	return addon.Definition{
		ID: "plex",
		Views: []addon.View{
			{Name: "recently_added", Tab: "media", Options: addon.Options{"limit": addon.Limit}},
		},
		Configure: addon.Service(func(connection addon.Connection) []addon.Operation {
			history.connection.Store(&connection)
			return operations(connection)
		}),
	}
}

func operations(connection addon.Connection) []addon.Operation {
	routes := SignIn(connection, "plex")
	return append(
		routes,
		addon.Operation{
			Pattern:  "GET /v1/addons/plex/arrivals",
			Audience: addon.Members,
			Handle:   arrivals(connection),
		},
		artwork(connection),
	)
}

func plexHeaders(request *http.Request) http.Header {
	headers := make(http.Header)
	headers.Set("Accept", "application/json")
	headers.Set("X-Plex-Product", "Homelab iOS")
	headers.Set("X-Plex-Client-Identifier", request.Header.Get("X-Homelab-Device"))
	return headers
}

func artwork(connection addon.Connection) addon.Operation {
	const path = "/library/metadata/{id}/thumb/{timestamp}"
	return addon.Operation{
		Pattern: "GET /v1/addons/plex" + path, Audience: addon.Members,
		Handle: func(response http.ResponseWriter, request *http.Request) {
			headers := plexHeaders(request)

			client := library{connection, headers}
			identifier, err := client.connect(request.Context())
			if err != nil {
				logFailure(request.Context(), "artwork_identity", err)
				response.WriteHeader(502)
				return
			}
			if err := client.authorize(request.Context(), identifier, request.Header.Get("X-Homelab-Library")); err != nil {
				logFailure(request.Context(), "artwork_authorize", err)
				response.WriteHeader(403)
				return
			}
			outbound := upstream.Request{
				Origin: connection.Origin, Path: upstream.NumericPath(request, path), Headers: headers,
			}
			outbound.Send(response, request, connection.Transport)
		},
	}
}
