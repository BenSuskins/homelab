package plex

import (
	"net/http"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func Definition() addon.Definition {
	return addon.Definition{
		ID: "plex",
		Views: []addon.View{
			{Name: "recently_added", Tab: "media", Options: "limit"},
		},
		Configure: addon.Service(operations),
	}
}

func operations(connection addon.Connection) []addon.Operation {
	routes := SignIn(connection, "plex")
	return append(routes,
		addon.Operation{Pattern: "GET /v1/addons/plex/arrivals", Audience: addon.Members, Handle: browse(connection, false)},
		addon.Operation{Pattern: "GET /v1/addons/plex/watched", Audience: addon.Members, Handle: browse(connection, true)},
		endpoint(connection, "plex", "GET", connection.Origin, "/library/metadata/{id}/thumb/{timestamp}"),
	)
}

func plexHeaders(request *http.Request) http.Header {
	headers := make(http.Header)
	headers.Set("Accept", "application/json")
	for _, name := range []string{"X-Plex-Product", "X-Plex-Client-Identifier"} {
		headers.Set(name, request.Header.Get(name))
	}
	return headers
}

// Seerr authentication uses Plex PINs independently of library access.
func SignIn(connection addon.Connection, id string) []addon.Operation {
	return []addon.Operation{
		endpoint(connection, id, "POST", "https://plex.tv", "/api/v2/pins"),
		endpoint(connection, id, "GET", "https://plex.tv", "/api/v2/pins/{id}"),
	}
}

func endpoint(connection addon.Connection, id, method, origin, path string) addon.Operation {
	return addon.Operation{
		Pattern: method + " /v1/addons/" + id + path, Audience: addon.Members,
		Handle: func(response http.ResponseWriter, request *http.Request) {
			headers := plexHeaders(request)
			if origin == connection.Origin {
				client := library{connection, headers}
				identifier, err := client.connect(request.Context())
				if err != nil {
					response.WriteHeader(502)
					return
				}
				if err := client.authorize(request.Context(), identifier, request.Header.Get("X-Plex-Token")); err != nil {
					response.WriteHeader(403)
					return
				}
			}
			outbound := upstream.Request{
				Origin: origin, Path: upstream.NumericPath(request, path), Headers: headers,
				Query: upstream.Params(request, "strong"),
			}
			outbound.Send(response, request, connection.Transport)
		},
	}
}
