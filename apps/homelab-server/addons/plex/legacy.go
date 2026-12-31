package plex

import (
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strconv"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// These routes serve apps built before /v1/media. Delete this file and its view once
// every phone has a newer build.
func legacyRoutes(connection addon.Connection) []addon.Operation {
	return append(
		LegacySignIn(connection, "plex"),
		addon.Operation{
			Pattern: "GET /v1/addons/plex/arrivals", Audience: addon.Members, Handle: legacyArrivals(connection),
		},
		addon.Operation{
			Pattern:  "GET /v1/addons/plex/library/metadata/{id}/thumb/{timestamp}",
			Audience: addon.Members,
			Handle:   legacyArtwork(connection),
		},
	)
}

func LegacySignIn(connection addon.Connection, id string) []addon.Operation {
	accounts := Accounts{connection.Transport}
	base := "/v1/addons/" + id + "/login"
	return []addon.Operation{
		{
			Pattern: "POST " + base, Audience: addon.Members,
			Handle: func(response http.ResponseWriter, request *http.Request) {
				grant, err := accounts.Begin(request.Context(), request.Header.Get("X-Homelab-Device"))
				if err != nil {
					response.WriteHeader(legacyStatus(err))
					return
				}
				writeLegacy(response, map[string]any{
					"id": grant.ID, "authorizationURL": grant.URL, "expiresAt": grant.Expires.Unix(),
				})
			},
		},
		{
			Pattern: "GET " + base + "/{id}", Audience: addon.Members,
			Handle: func(response http.ResponseWriter, request *http.Request) {
				grant, err := strconv.Atoi(request.PathValue("id"))
				if err != nil || grant <= 0 {
					response.WriteHeader(http.StatusBadRequest)
					return
				}
				token, err := accounts.Token(request.Context(), request.Header.Get("X-Homelab-Device"), grant)
				if err != nil {
					response.WriteHeader(legacyStatus(err))
					return
				}
				writeLegacy(response, map[string]string{"token": token})
			},
		},
	}
}

func legacyArrivals(connection addon.Connection) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		items, server, err := Library{connection}.recent(request.Context(), legacyAccess(request))
		if err != nil {
			response.WriteHeader(legacyStatus(err))
			return
		}
		writeLegacy(response, map[string]any{"server": server, "items": items})
	}
}

func legacyArtwork(connection addon.Connection) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		artwork := request.PathValue("id") + "-" + request.PathValue("timestamp")
		image, err := Library{connection}.Artwork(request.Context(), legacyAccess(request), artwork)
		if err != nil {
			response.WriteHeader(legacyStatus(err))
			return
		}
		response.Header().Set("Content-Type", image.ContentType)
		_, err = io.Copy(response, image.Body)
		if errors.Join(err, image.Body.Close()) != nil {
			slog.Warn("send library artwork failed")
		}
	}
}

func legacyAccess(request *http.Request) media.LibraryAccess {
	return media.LibraryAccess{
		Device: request.Header.Get("X-Homelab-Device"),
		Token:  request.Header.Get("X-Homelab-Library"),
	}
}

func legacyStatus(err error) int {
	switch {
	case errors.Is(err, media.ErrNoAccess):
		return http.StatusForbidden
	case errors.Is(err, media.ErrInvalid):
		return http.StatusBadRequest
	default:
		return http.StatusBadGateway
	}
}

func writeLegacy(response http.ResponseWriter, value any) {
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(value); err != nil {
		slog.Error("Failed to write JSON response")
	}
}
