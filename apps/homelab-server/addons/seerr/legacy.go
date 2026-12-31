package seerr

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"unicode"

	"golang.org/x/text/unicode/norm"

	"github.com/BenSuskins/homelab/apps/homelab-server/addons/plex"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// The routes in this file serve apps built before /v1/media. Delete it, and the views
// marked in Definition, once every phone has a newer build.

func requestRoutes(connection addon.Connection) []addon.Operation {
	provider := client{connection}
	return []addon.Operation{
		{Pattern: "GET /v1/addons/seerr/request", Audience: addon.Members, Handle: provider.page},
		{Pattern: "POST /v1/addons/seerr/request", Audience: addon.Members, Handle: provider.create},
		{Pattern: "PUT /v1/addons/seerr/request/{id}", Audience: addon.Members, Handle: provider.edit},
		{
			Pattern:  "DELETE /v1/addons/seerr/request/{id}",
			Audience: addon.Members,
			Handle:   provider.removeRequest,
		},
	}
}

func send(response http.ResponseWriter, value any) {
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(value); err != nil {
		slog.Warn("failed to write Seerr response")
	}
}

func (provider client) page(response http.ResponseWriter, request *http.Request) {
	input := request.URL.Query()
	kind := input.Get("kind")
	offset, err := strconv.ParseUint(input.Get("offset"), 10, 32)
	if _, ok := filters[input.Get("status")]; !ok || err != nil || kind != "all" && kind != "movie" && kind != "tv" {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	session := provider.session(response, request)
	page, err := session.requests(request.Context(), input.Get("status"), kind, input.Get("scope"), offset)
	if err != nil {
		writeFailure(response, err)
		return
	}
	body := map[string]any{
		"summary": summarize(page.rows), "homeSummary": summarize(newestRows(page.rows, input.Get("summaryLimit"))),
		"viewer":     map[string]bool{"canManageRequests": page.manages},
		"results":    page.rows,
		"nextOffset": page.next,
		"hasMore":    page.more,
	}
	if page.total != nil {
		body["total"] = *page.total
	}
	send(response, body)
}

func newestRows(rows []mediaRequest, limit string) []mediaRequest {
	if count, err := strconv.Atoi(limit); err == nil && count > 0 && count < len(rows) {
		return rows[:count]
	}
	return rows
}

func decode(request *http.Request, value any) bool {
	decoder := json.NewDecoder(request.Body)
	decoder.DisallowUnknownFields()
	return decoder.Decode(value) == nil && decoder.Decode(new(any)) == io.EOF
}

func (provider client) create(response http.ResponseWriter, request *http.Request) {
	var input struct {
		selection
		Kind string `json:"kind"`
		ID   int    `json:"id"`
	}
	if !decode(request, &input) || input.ID <= 0 || input.Kind != "movie" && input.Kind != "tv" {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	item, err := provider.session(response, request).create(request.Context(), input.Kind, input.ID, input.selection)
	if err != nil {
		writeFailure(response, err)
		return
	}
	send(response, item)
}

func (provider client) edit(response http.ResponseWriter, request *http.Request) {
	var input selection
	id, err := strconv.Atoi(request.PathValue("id"))
	if err != nil || id < 0 || !decode(request, &input) {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	item, err := provider.session(response, request).edit(request.Context(), id, input)
	if err != nil {
		writeFailure(response, err)
		return
	}
	send(response, item)
}

func (provider client) removeRequest(response http.ResponseWriter, request *http.Request) {
	id, err := strconv.Atoi(request.PathValue("id"))
	if err != nil || id < 0 {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	if err := provider.session(response, request).remove(request.Context(), id); err != nil {
		writeFailure(response, err)
		return
	}
	response.WriteHeader(http.StatusNoContent)
}

func (provider client) picks(response http.ResponseWriter, request *http.Request, history History) {
	access := media.LibraryAccess{
		Device: request.Header.Get("X-Homelab-Device"), Token: request.Header.Get("X-Homelab-Library"),
	}
	rows, err := provider.session(response, request).picks(request.Context(), history(request.Context(), access))
	if err != nil {
		writeFailure(response, err)
		return
	}
	send(response, rows)
}

func normalized(name string) string {
	return strings.Map(func(letter rune) rune {
		if unicode.Is(unicode.Mn, letter) {
			return -1
		}
		return unicode.ToLower(letter)
	}, norm.NFD.String(strings.TrimSpace(name)))
}

func (provider client) catalog(path string) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		session := provider.session(response, request)
		ctx := request.Context()
		route := upstream.NumericPath(request, path)
		if route == "" {
			response.WriteHeader(400)
			return
		}
		query := upstream.Params(request, "query", "page", "timeWindow", "mediaType")
		kind := ""
		switch {
		case strings.HasPrefix(route, "discover/movies"):
			kind = "movie"
		case strings.HasPrefix(route, "discover/tv"):
			kind = "tv"
		case route == "discover/trending":
			kind = query.Get("mediaType")
		}
		match := route == "match"
		if match {
			route = "search"
			query = url.Values{"query": {request.URL.Query().Get("title")}}
		}
		// Seerr rejects "+" as a space. Encode has already escaped literal pluses.
		encoded := strings.ReplaceAll(query.Encode(), "+", "%20")
		var page catalogPage
		if err := session.get(ctx, route+"?"+encoded, &page); err != nil {
			writeFailure(response, err)
			return
		}
		items := catalogCards(page.Results, kind, match, request.URL.Query().Has("series"), query.Get("query"))
		send(response, map[string]any{"results": items, "totalPages": page.TotalPages})
	}
}

func catalogCards(results []candidate, kind string, match, series bool, query string) []card {
	items := []card{}
	for _, entry := range results {
		item := entry.ready(kind)
		if item.Kind != "movie" && item.Kind != "tv" {
			continue
		}
		if match {
			if series != (item.Kind == "tv") || normalized(item.Title) != normalized(query) {
				continue
			}
			items = append(items, item)
			break
		}
		items = append(items, item)
	}
	return items
}

type discoveryRow struct {
	Source string `json:"source"`
	Kind   string `json:"kind"`
	Title  string `json:"title"`
}

var discovery = []discoveryRow{
	{"popular", "movie", "Popular movies"},
	{"popular", "tv", "Popular TV shows"},
	{"trending", "movie", "Trending movies"},
	{"trending", "tv", "Trending TV shows"},
	{"upcoming", "movie", "Upcoming movies"},
	{"upcoming", "tv", "Upcoming TV shows"},
	{"genres", "movie", "Movie genres"},
	{"genres", "tv", "TV genres"},
}

func (provider client) present(response http.ResponseWriter, request *http.Request) {
	title, err := strconv.Atoi(request.PathValue("id"))
	if err != nil {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	selected, err := strconv.Atoi(request.URL.Query().Get("selected"))
	if request.URL.Query().Has("selected") && (err != nil || selected < 1) {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	plan, err := provider.session(response, request).present(request.Context(), request.PathValue("kind"), title, selected)
	if err != nil {
		writeFailure(response, err)
		return
	}
	send(response, plan)
}

func (provider client) deleteTitle(response http.ResponseWriter, request *http.Request) {
	title, err := strconv.Atoi(request.PathValue("id"))
	if err != nil {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	record, err := strconv.Atoi(request.URL.Query().Get("record"))
	if err != nil {
		response.WriteHeader(http.StatusConflict)
		return
	}
	err = provider.session(response, request).deleteTitle(request.Context(), request.PathValue("kind"), title, record)
	if err != nil {
		writeFailure(response, err)
		return
	}
	response.WriteHeader(http.StatusNoContent)
}

func (provider client) session(response http.ResponseWriter, request *http.Request) *session {
	return &session{client: provider, token: request.Header.Get("X-Homelab-Media"), rotate: func(token string) {
		response.Header().Set("X-Homelab-Media", token)
	}}
}

func writeFailure(response http.ResponseWriter, err error) {
	var failure rejection
	if errors.As(err, &failure) {
		response.WriteHeader(failure.status)
		if _, err := response.Write(failure.body); err != nil {
			slog.Warn("failed to write Seerr error response")
		}
		return
	}
	response.WriteHeader(http.StatusBadGateway)
}

// History returns what a person watched, latest first.
type History func(context.Context, media.LibraryAccess) []media.TitleID

func legacyRoutes(connection addon.Connection, history History) []addon.Operation {
	routes := append(plex.LegacySignIn(connection, "seerr"), requestRoutes(connection)...)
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
