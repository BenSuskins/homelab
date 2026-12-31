package addontest

import (
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"sync"
)

// GitHub records dispatches as queued runs.
type GitHub struct {
	mutex sync.Mutex
	runs  []map[string]any
}

func (fake *GitHub) ServeHTTP(response http.ResponseWriter, request *http.Request) {
	fake.mutex.Lock()
	defer fake.mutex.Unlock()
	switch request.Method + " " + request.URL.Path {
	case "POST /repos/example/infrastructure/actions/workflows/update.yml/dispatches":
		identifier := len(fake.runs) + 1
		fake.runs = append(
			fake.runs,
			map[string]any{
				"id":       identifier,
				"status":   "queued",
				"html_url": fmt.Sprintf("https://example.org/runs/%d", identifier),
			},
		)
		response.WriteHeader(http.StatusNoContent)
	case "GET /repos/example/infrastructure/actions/workflows/update.yml/runs":
		if fake.runs == nil {
			fake.runs = []map[string]any{}
		}
		writeJSON(response, map[string]any{"workflow_runs": fake.runs})
	case "GET /repos/example/infrastructure/actions/workflows/terraform.yml/runs",
		"GET /repos/example/infrastructure/actions/workflows/clean.yml/runs":
		writeText(response, `{"workflow_runs":[]}`)
	case "POST /repos/example/infrastructure/actions/runs/1/cancel":
		response.WriteHeader(http.StatusAccepted)
	case "POST /graphql":
		writeText(response, `{"data":{"repository":{"pullRequests":{"nodes":[
			{"number":3,"title":"Update images","mergeable":"MERGEABLE","createdAt":"2026-01-01T12:00:00Z"}]}}}}`)
	case "GET /repos/example/infrastructure/pulls/3":
		writeText(response, `{"number":3,"title":"Update images","state":"open","mergeable":true,
			"created_at":"2026-01-01T12:00:00Z","base":{"ref":"main"}}`)
	case "PUT /repos/example/infrastructure/pulls/3/merge":
		response.WriteHeader(http.StatusConflict)
		writeText(response, `{"message":"Base branch was modified"}`)
	default:
		http.NotFound(response, request)
	}
}

type Prometheus struct{ Host string }

func (fake Prometheus) ServeHTTP(response http.ResponseWriter, request *http.Request) {
	switch request.URL.Path {
	case "/api/v1/query":
		writeFormatted(
			response,
			`{"status":"success","data":{"result":[{"metric":{"name":"web","group":%q},"value":[1,"1"]}]}}`,
			fake.Host,
		)
	case "/api/v1/query_range":
		end := json.Number(request.URL.Query().Get("end"))
		writeJSON(response, map[string]any{"status": "success", "data": map[string]any{"result": []any{map[string]any{
			"metric": map[string]string{"host": fake.Host},
			"values": [][]any{{1, "NaN"}, {end, "0.25"}},
		}}}})
	default:
		http.NotFound(response, request)
	}
}

type Loki struct{ Line string }

func (fake Loki) ServeHTTP(response http.ResponseWriter, request *http.Request) {
	switch request.URL.Path {
	case "/loki/api/v1/query_range":
		writeFormatted(
			response,
			`{"status":"success","data":{"result":[{"stream":{"host":"lab","container":"app"},"values":[["1000000000",%q]]}]}}`,
			fake.Line,
		)
	case "/loki/api/v1/label/host/values":
		writeText(response, `{"status":"success","data":["lab"]}`)
	case "/loki/api/v1/label/container/values":
		writeText(response, `{"status":"success","data":["app"]}`)
	default:
		http.NotFound(response, request)
	}
}

type Plex struct{ Title string }

func (fake Plex) ServeHTTP(response http.ResponseWriter, request *http.Request) {
	switch request.URL.Path {
	case "/api/v2/pins":
		if request.Method != "POST" || request.URL.Query().Get("strong") != "true" ||
			request.Header.Get("X-Plex-Client-Identifier") == "" {
			response.WriteHeader(http.StatusBadRequest)
			return
		}
		response.WriteHeader(http.StatusCreated)
		writeText(response, `{"id":42,"code":"sample","expires_in":300}`)
	case "/api/v2/pins/42":
		writeText(response, `{"id":42,"authToken":"library"}`)
	case "/identity":
		writeText(response, `{"MediaContainer":{"machineIdentifier":"home"}}`)
	case "/api/v2/resources":
		writeText(response, `[{"clientIdentifier":"home","accessToken":"local"}]`)
	case "/library/sections":
		writeText(response, `{"MediaContainer":{"Directory":[{"type":"movie","key":"1"}]}}`)
	case "/library/sections/1/all":
		writeFormatted(
			response,
			`{"MediaContainer":{"Metadata":[{"ratingKey":"1","title":%q,"addedAt":12,"thumb":"/library/metadata/1/thumb/12"}]}}`,
			fake.Title,
		)
	case "/library/metadata/1/thumb/12":
		response.Header().Set("Content-Type", "image/jpeg")
		writeText(response, "poster")
	default:
		http.NotFound(response, request)
	}
}

type Seerr struct {
	Permissions int
	mutex       sync.Mutex
	requests    []map[string]any
}

func (fake *Seerr) ServeHTTP(response http.ResponseWriter, request *http.Request) {
	fake.mutex.Lock()
	defer fake.mutex.Unlock()
	switch request.Method + " " + request.URL.Path {
	case "GET /api/v1/auth/me":
		writeFormatted(response, `{"id":7,"permissions":%d}`, fake.Permissions)
	case "POST /api/v1/request":
		var input struct {
			MediaType string
			MediaID   int
		}
		if json.NewDecoder(request.Body).Decode(&input) != nil || input.MediaID == 0 {
			response.WriteHeader(400)
			return
		}
		item := map[string]any{
			"id":     len(fake.requests) + 1,
			"status": 1,
			"media":  map[string]any{"mediaType": input.MediaType, "tmdbId": input.MediaID},
		}
		fake.requests = append(fake.requests, item)
		writeJSON(response, item)
	case "GET /api/v1/search":
		writeText(response, `{"results":[{"id":42,"mediaType":"movie","title":"Arrival"}]}`)
	case "GET /api/v1/movie/42":
		writeText(response, `{"id":42,"title":"Arrival","runtime":116,"genres":[{"id":1,"name":"Drama"}]}`)
	case "GET /api/v1/tv/8":
		writeText(response, `{"id":8,"name":"Show","externalIds":{"tvdbId":77},"mediaInfo":{"id":3,"status":5}}`)
	case "POST /api/v1/auth/plex":
		http.SetCookie(response, &http.Cookie{Name: "connect.sid", Value: "signed-in", Secure: true, HttpOnly: true})
		writeText(response, `{"id":7}`)
	case "GET /api/v1/request":
		if fake.Permissions == 0 && request.URL.Query().Get("requestedBy") != "7" {
			response.WriteHeader(403)
			return
		}
		writeJSON(response, map[string]any{"results": fake.requests, "pageInfo": map[string]int{"results": len(fake.requests)}})
	default:
		// Seerr takes Plex accounts, so its sign-in goes to Plex.
		Plex{}.ServeHTTP(response, request)
	}
}

type Queue struct {
	mutex       sync.Mutex
	stopped     bool
	alternative bool
	download    string
}

func (fake *Queue) ServeHTTP(response http.ResponseWriter, request *http.Request) {
	fake.mutex.Lock()
	defer fake.mutex.Unlock()
	switch request.Method + " " + request.URL.Path {
	case "GET /api/v2/app/version":
		writeText(response, "v5.0.1")
	case "POST /api/v2/torrents/stop", "POST /api/v2/torrents/start":
		if request.PostFormValue("hashes") != "all" {
			response.WriteHeader(400)
			return
		}
		fake.stopped = request.URL.Path == "/api/v2/torrents/stop"
	case "GET /api/v2/torrents/info":
		state := "stalledDL"
		if fake.stopped {
			state = "stoppedDL"
		}
		writeFormatted(
			response,
			`[{"name":"Test","state":%q,"hash":"0123456789012345678901234567890123456789","progress":0.5}]`,
			state,
		)
	case "GET /api/v2/transfer/speedLimitsMode":
		if fake.alternative {
			writeText(response, "1")
		} else {
			writeText(response, "0")
		}
	case "POST /api/v2/transfer/setSpeedLimitsMode":
		fake.alternative = request.PostFormValue("mode") == "1"
	case "POST /api/v2/transfer/setDownloadLimit":
		fake.download = request.PostFormValue("limit")
	case "GET /api/v2/transfer/downloadLimit":
		if fake.download == "" {
			fake.download = "0"
		}
		writeText(response, fake.download)
	case "GET /api/v2/transfer/uploadLimit":
		writeText(response, "0")
	default:
		http.NotFound(response, request)
	}
}

// Searcher stands in for Sonarr and Radarr, which serve the same kind of API.
type Searcher struct{}

func (Searcher) ServeHTTP(response http.ResponseWriter, request *http.Request) {
	query := request.URL.Query()
	switch route := request.Method + " " + request.URL.Path; {
	case request.Header.Get("X-Api-Key") == "":
		response.WriteHeader(http.StatusUnauthorized)
	case route == "GET /api/v3/movie" && query.Get("tmdbId") == "42":
		writeText(response, `[{"id":5,"monitored":true,"hasFile":false}]`)
	case route == "GET /api/v3/series" && query.Get("tvdbId") == "77":
		writeText(response, "["+series+"]")
	case route == "GET /api/v3/series/5":
		writeText(response, series)
	case route == "GET /api/v3/episode" && query.Get("seriesId") == "5" && query.Get("seasonNumber") == "1":
		writeText(response, `[{"id":12,"episodeNumber":2,"title":"Second","airDateUtc":"2020-01-08T00:00:00Z","monitored":true},
			{"id":11,"episodeNumber":1,"title":"First","airDateUtc":"2020-01-01T00:00:00Z","hasFile":true,"monitored":true}]`)
	case strings.HasPrefix(request.URL.Path, "/api/v3/release"):
		serveReleases(response, request)
	case route == "GET /api/v3/queue/details":
		writeText(response, `[{"id":70,"movieId":5,"seriesId":5,"seasonNumber":1,"episodeId":11,"title":"Bad.Release",
			"downloadId":"A","size":100,"sizeleft":50,"statusMessages":[{"messages":["Stalled"]}]},
			{"id":71,"movieId":5,"seriesId":5,"seasonNumber":1,"episodeId":12,"title":"Bad.Release","downloadId":"A"},
			{"id":80,"title":"Odd.Release","downloadId":"B","status":"completed","trackedDownloadStatus":"warning",
			"statusMessages":[{"title":"Title mismatch","messages":[]},{"title":"file.mkv","messages":["Sample"]}]},
			{"id":81,"title":"Fine.Release","downloadId":"C","status":"completed","trackedDownloadStatus":"ok"}]`)
	case route == "DELETE /api/v3/queue/70" && query.Get("blocklist") == "true" && query.Get("removeFromClient") == "true":
		writeText(response, "{}")
	case route == "POST /api/v3/command":
		startSearch(response, request)
	case route == "GET /api/v3/command/1":
		writeText(response, `{"id":1,"status":"completed","message":"Completed search for 1 movies. 1 reports downloaded."}`)
	case route == "GET /api/v3/command/2":
		writeText(response, `{"id":2,"status":"completed","message":"Season search completed. 0 reports downloaded."}`)
	default:
		http.NotFound(response, request)
	}
}

func serveReleases(response http.ResponseWriter, request *http.Request) {
	if request.Method == http.MethodGet {
		writeText(response, `[{"guid":"a","indexerId":3,"title":"Good.Release","indexer":"Index","size":2147483648,"age":1,
			"seeders":9,"downloadAllowed":true,"quality":{"quality":{"name":"WEBDL-1080p"}}},
			{"guid":"b","indexerId":3,"title":"Huge.Release","downloadAllowed":true,"rejections":["Too large"]}]`)
		return
	}
	var input struct {
		GUID      string
		IndexerID int
	}
	if json.NewDecoder(request.Body).Decode(&input) != nil || input.GUID != "a" || input.IndexerID != 3 {
		response.WriteHeader(http.StatusNotFound)
		return
	}
	writeText(response, "{}")
}

const series = `{"id":5,"monitored":true,"seasons":[
	{"seasonNumber":1,"monitored":true,"statistics":{"episodeFileCount":1,"episodeCount":2}}]}`

func startSearch(response http.ResponseWriter, request *http.Request) {
	var input struct {
		Name                 string
		MovieIDs, EpisodeIDs []int
		SeriesID             int
		SeasonNumber         *int
	}
	if json.NewDecoder(request.Body).Decode(&input) != nil {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	search := 0
	switch {
	case input.Name == "MoviesSearch" && len(input.MovieIDs) == 1, input.Name == "SeriesSearch" && input.SeriesID == 5:
		search = 1
	case input.Name == "SeasonSearch" && input.SeriesID == 5 && input.SeasonNumber != nil:
		search = 2
	case input.Name == "EpisodeSearch" && len(input.EpisodeIDs) == 1:
		search = 3
	default:
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	response.WriteHeader(http.StatusCreated)
	writeFormatted(response, `{"id":%d,"status":"queued"}`, search)
}

func writeText(response http.ResponseWriter, value string) {
	if _, err := io.WriteString(response, value); err != nil {
		slog.Error("write fake response")
	}
}

func writeFormatted(response http.ResponseWriter, format string, values ...any) {
	if _, err := fmt.Fprintf(response, format, values...); err != nil {
		slog.Error("write fake response")
	}
}

func writeJSON(response http.ResponseWriter, value any) {
	if err := json.NewEncoder(response).Encode(value); err != nil {
		slog.Error("write fake response")
	}
}
