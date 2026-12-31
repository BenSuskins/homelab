package seerr

import (
	"net/http"
	"path"
	"slices"
	"strconv"
	"strings"

	"go.yaml.in/yaml/v4"

	"github.com/BenSuskins/homelab/apps/homelab-server/addons/plex"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func Definition(area *addon.Area, products *media.Products) addon.Definition {
	configure := addon.Service(func(connection addon.Connection) []addon.Operation {
		products.UseSignIn(plex.Accounts{Transport: connection.Transport})
		products.UseCatalogue(Catalogue{client{connection}})
		return append(legacyRoutes(connection, products.Watched), addon.Operation{
			Pattern:  "GET /v1/images/t/p/{size}/{file}",
			Audience: addon.Members,
			Handle:   poster(connection),
		})
	})
	limit := addon.Options{"limit": addon.Limit}
	requests := addon.Options{"limit": addon.Limit, "hide_when_empty": addon.Boolean}
	return addon.Definition{
		ID:   "seerr",
		Area: area,
		Views: []addon.View{
			{Area: area.ID, Name: "my_requests", Tab: "home", Options: requests},
			{Area: area.ID, Name: "discovery", Tab: "media", Options: limit},
			{Area: area.ID, Name: "requests", Tab: "media"},
			// For apps that predate the media routes. See legacy.go.
			{Name: "my_requests", Tab: "home", Options: requests},
			{Name: "discovery", Tab: "media", Options: limit},
			{Name: "requests", Tab: "media"},
		},
		Events: mediaEvents(),
		Configure: func(node yaml.Node) (addon.Integration, error) {
			integration, err := configure(node)
			integration.Public = map[string]any{"discovery": discovery}
			return integration, err
		},
	}
}

func poster(connection addon.Connection) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		size, file := request.PathValue("size"), request.PathValue("file")
		width, err := strconv.Atoi(strings.TrimPrefix(size, "w"))
		if size != "original" && (err != nil || width <= 0 || size != "w"+strconv.Itoa(width)) {
			response.WriteHeader(400)
			return
		}
		if !slices.Contains([]string{".jpg", ".png", ".webp"}, path.Ext(file)) ||
			strings.ContainsAny(file, "/\\%") {
			response.WriteHeader(400)
			return
		}
		image := upstream.Request{Origin: "https://image.tmdb.org", Path: "/t/p/" + size + "/" + file}
		image.Send(response, request, connection.Transport)
	}
}

func mediaCookie(value string) string {
	if value == "" {
		return ""
	}
	cookie := http.Cookie{Name: "connect.sid", Value: value}
	if cookie.Valid() != nil {
		return ""
	}
	return cookie.String()
}
