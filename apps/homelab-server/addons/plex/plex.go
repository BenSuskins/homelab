package plex

import (
	"net/http"
	"strings"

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
	for _, path := range []string{"/api/v2/resources", "/library/sections", "/library/sections/{section}/all", "/library/metadata/{id}", "/library/metadata/{id}/thumb/{timestamp}"} {
		origin := connection.Origin
		if path == "/api/v2/resources" {
			origin = "https://clients.plex.tv"
		}
		routes = append(routes, endpoint(connection, "plex", "GET", origin, path))
	}
	return routes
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
			headers := make(http.Header)
			for name, values := range request.Header {
				if strings.HasPrefix(strings.ToLower(name), "x-plex-") {
					headers[name] = values
				}
			}
			outbound := upstream.Request{
				Origin: origin, Path: upstream.NumericPath(request, path), Headers: headers,
				Query: upstream.Params(
					request,
					"strong",
					"includeHttps",
					"includeRelay",
					"includeIPv6",
					"type",
					"sort",
					"includeGuids",
				),
			}
			outbound.Send(response, request, connection.Transport)
		},
	}
}
