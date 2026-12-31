// Package plex adapts Plex to the media library and sign-in ports.
package plex

import (
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func Definition(area *addon.Area, products *media.Products) addon.Definition {
	recentlyAdded := addon.Options{"limit": addon.Limit}
	return addon.Definition{
		ID:   "plex",
		Area: area,
		Views: []addon.View{
			{Area: area.ID, Name: "recently_added", Tab: "media", Options: recentlyAdded},
			// For apps that predate the media routes. See legacy.go.
			{Name: "recently_added", Tab: "media", Options: recentlyAdded},
		},
		Configure: addon.Service(func(connection addon.Connection) []addon.Operation {
			products.UseLibrary(Library{connection})
			products.UseSignIn(Accounts{connection.Transport})
			return legacyRoutes(connection)
		}),
	}
}
