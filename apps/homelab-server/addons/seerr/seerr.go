package seerr

import (
	"context"
	"encoding/json"
	"errors"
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

// History returns what a person watched, latest first.
type History func(context.Context, media.LibraryAccess) []media.TitleID

func Definition(area *addon.Area, products *media.Products) addon.Definition {
	configure := addon.Service(func(connection addon.Connection) []addon.Operation {
		products.UseSignIn(plex.Accounts{Transport: connection.Transport})
		return operations(connection, products.Watched)
	})
	return addon.Definition{
		ID:   "seerr",
		Area: area,
		Views: []addon.View{
			{
				Name:    "my_requests",
				Tab:     "home",
				Options: addon.Options{"limit": addon.Limit, "hide_when_empty": addon.Boolean},
			},
			{Name: "discovery", Tab: "media", Options: addon.Options{"limit": addon.Limit}},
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

func operations(connection addon.Connection, history History) []addon.Operation {
	routes := append(plex.LegacySignIn(connection, "seerr"), requestRoutes(connection)...)
	routes = append(
		routes,
		addon.Operation{
			Pattern:  "GET /v1/images/t/p/{size}/{file}",
			Audience: addon.Members,
			Handle:   poster(connection),
		},
	)
	provider := client{connection}
	for _, path := range []string{"search", "match", "discover/trending", "discover/movies", "discover/tv", "discover/movies/upcoming", "discover/tv/upcoming", "discover/movies/genre/{id}", "discover/tv/genre/{id}"} {
		routes = append(
			routes,
			addon.Operation{
				Pattern:  "GET /v1/addons/seerr/" + path,
				Audience: addon.Members,
				Handle:   provider.catalog(path),
			},
		)
	}
	routes = append(
		routes,
		addon.Operation{
			Pattern:  "GET /v1/addons/seerr/picks",
			Audience: addon.Members,
			Handle:   func(response http.ResponseWriter, request *http.Request) { provider.picks(response, request, history) },
		},
		addon.Operation{
			Pattern:  "GET /v1/addons/seerr/presentation/{kind}/{id}",
			Audience: addon.Members,
			Handle:   provider.present,
		},
		addon.Operation{
			Pattern:  "DELETE /v1/addons/seerr/presentation/{kind}/{id}",
			Audience: addon.Members,
			Handle:   provider.deleteTitle,
		},
	)
	for _, pattern := range []string{
		"GET discover/genreslider/movie", "GET discover/genreslider/tv", "GET movie/{id}", "GET tv/{id}",
		"POST auth/plex", "POST auth/logout",
	} {
		method, path, _ := strings.Cut(pattern, " ")
		routes = append(
			routes,
			addon.Operation{
				Pattern:  method + " /v1/addons/seerr/" + path,
				Audience: addon.Members,
				Handle:   endpoint(connection, path),
			},
		)
	}
	return routes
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

func endpoint(connection addon.Connection, path string) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		outbound := upstream.Request{
			Origin: connection.Origin, Path: upstream.NumericPath(request, "/api/v1/"+path),
			Headers: make(http.Header), Response: sessionCookie,
			Query: upstream.Params(
				request,
				"query",
				"page",
				"mediaType",
				"timeWindow",
				"is4k",
			),
		}
		outbound.Headers.Set("Cookie", mediaCookie(request.Header.Get("X-Homelab-Media")))
		if request.Method == "POST" {
			payload, err := body(request, path)
			if err != nil {
				response.WriteHeader(400)
				return
			}
			outbound.Body = string(payload)
			outbound.Headers.Set("Content-Type", "application/json")
		}
		outbound.Send(response, request, connection.Transport)
	}
}

func body(request *http.Request, path string) ([]byte, error) {
	var fields map[string]json.RawMessage
	if err := json.NewDecoder(request.Body).Decode(&fields); err != nil {
		return nil, err
	}
	allowed := map[string][]string{
		"auth/plex": {"authToken"},
	}
	for key := range fields {
		if !slices.Contains(allowed[path], key) {
			return nil, errors.New("unknown field")
		}
	}
	return json.Marshal(fields)
}

func sessionCookie(result *http.Response, headers http.Header) {
	for _, cookie := range result.Cookies() {
		if cookie.Name == "connect.sid" {
			headers.Set("X-Homelab-Media", cookie.Value)
		}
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
