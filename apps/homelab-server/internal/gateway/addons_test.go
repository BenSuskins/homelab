package gateway

import (
	"net/http"
	"net/http/httptest"
	"net/url"
	"slices"
	"strings"
	"sync"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/session"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addontest"
)

// Exercise the same contracts over real HTTP without contacting a live provider.
type loopback struct {
	origin    *url.URL
	transport http.RoundTripper
}

func (local loopback) RoundTrip(request *http.Request) (*http.Response, error) {
	outbound := request.Clone(request.Context())
	outbound.URL.Scheme = local.origin.Scheme
	outbound.URL.Host = local.origin.Host
	outbound.Host = local.origin.Host
	return local.transport.RoundTrip(outbound)
}

func TestAddonContracts(test *testing.T) {
	gateway, _ := fixture(test)
	providers := fakeProviders()
	switches := map[string]*addontest.Switch{}
	for index := range gateway.config.Addons {
		instance := &gateway.config.Addons[index]
		instance.integration, switches[instance.ID] = addontest.Bind(instance.integration,
			addontest.InMemory{Service: providers[instance.ID]})
	}
	handler := gateway.routes()
	user, widget, err := gateway.sessions.Start(session.Identity{Groups: []string{"household"}}, "")
	if err != nil {
		test.Fatal(err)
	}
	admin, _, err := gateway.sessions.Start(session.Identity{Groups: []string{"operators"}}, "")
	if err != nil {
		test.Fatal(err)
	}

	check := addonChecker(test, handler)
	check(admin, "POST", "deployments/workflows/update.yml/start", "", 204, "")

	exerciseAddons(check, user, widget, admin)
	connectProviders(test, providers, switches)
	exerciseAddons(check, user, widget, admin)

	// Only Plex is swapped. Seerr must resolve watched titles through its sibling.
	historyRead := false
	library := http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		if request.URL.Query().Get("sort") == "lastViewedAt:desc" {
			historyRead = true
		}
		providers["plex"].ServeHTTP(response, request)
	})
	if err := switches["plex"].Swap(addontest.InMemory{Service: library}); err != nil {
		test.Fatal(err)
	}
	check(user, "GET", "media/discover/suggestions", "", 200, `"shelves":[]`)
	if !historyRead {
		test.Fatal("Plex swap did not reach personal picks")
	}

	logs := switches["loki"]
	if err := logs.Swap(addontest.InMemory{Service: http.NotFoundHandler()}); err != nil {
		test.Fatal(err)
	}
	check(user, "GET", "logs?window=hour", "", 502, "")
	var readers sync.WaitGroup
	for range 20 {
		if err := logs.Swap(addontest.InMemory{Service: providers["loki"]}); err != nil {
			test.Fatal(err)
		}
		readers.Go(func() { check(user, "GET", "logs?window=hour", "", 200, "hello") })
	}
	readers.Wait()
}

func fakeProviders() map[string]http.Handler {
	return map[string]http.Handler{
		"github":      &addontest.GitHub{},
		"seerr":       &addontest.Seerr{},
		"qbittorrent": &addontest.Queue{},
		"prometheus":  addontest.Prometheus{Host: "lab"},
		"plex":        addontest.Plex{Title: "Arrival"},
		"loki":        addontest.Loki{Line: "hello"},
		"sonarr":      &addontest.Searcher{},
		"radarr":      &addontest.Searcher{},
	}
}

func addonChecker(test *testing.T, handler http.Handler) func(string, string, string, string, int, string) {
	return func(key, method, path, body string, status int, contains string) {
		test.Helper()
		incoming := httptest.NewRequest(method, route(path), strings.NewReader(body))
		incoming.Header.Set("Authorization", "Bearer "+key)
		incoming.Header.Set("X-Homelab-Media", "session")
		incoming.Header.Set("X-Homelab-Library", "library")
		incoming.Header.Set("X-Homelab-Device", "device")
		response := httptest.NewRecorder()
		handler.ServeHTTP(response, incoming)
		if response.Code != status || !strings.Contains(response.Body.String(), contains) {
			test.Errorf(
				"%s %s expected %d containing %q, got %d %.160s",
				method,
				path,
				status,
				contains,
				response.Code,
				response.Body.String(),
			)
		}
	}
}

// route leaves subjects alone and puts product paths under their addon.
func route(path string) string {
	subject, _, _ := strings.Cut(path, "/")
	subject, _, _ = strings.Cut(subject, "?")
	if slices.Contains([]string{"media", "health", "logs", "deployments", "home", "widgets"}, subject) {
		return "/v1/" + path
	}
	return "/v1/addons/" + path
}

func connectProviders(test *testing.T, providers map[string]http.Handler, switches map[string]*addontest.Switch) {
	test.Helper()
	for name, provider := range providers {
		server := httptest.NewServer(provider)
		test.Cleanup(server.Close)
		origin, err := url.Parse(server.URL)
		if err != nil {
			test.Fatal(err)
		}
		if err := switches[name].Swap(loopback{origin, server.Client().Transport}); err != nil {
			test.Fatal(err)
		}
	}
}

func exerciseAddons(check func(string, string, string, string, int, string), user, widget, admin string) {
	check(user, "GET", "home", "", 200, `"overview":{"title":"All systems healthy"`)
	check(user, "GET", "home", "", 200, `"title":"Pull requests"`)
	check(widget, "GET", "home", "", 403, "")
	check(widget, "GET", "widgets/deployments", "", 200, `"heading":"Running"`)
	check(widget, "GET", "widgets/pulls", "", 200, `"heading":"Pull requests"`)
	check(widget, "GET", "widgets/health", "", 200, `"value":"1/1"`)
	check(user, "GET", "deployments", "", 200, `"status":"queued"`)
	check(widget, "GET", "deployments", "", 403, "")
	check(user, "POST", "deployments/workflows/clean.yml/start", "", 403, "")
	check(admin, "POST", "deployments/workflows/update.yml/start", "", 409, "already running")
	check(admin, "POST", "deployments/runs/1/cancel", "", 204, "")
	check(user, "POST", "deployments/pulls/3/merge", "", 403, "")
	check(user, "GET", "deployments/pulls/3", "", 200, "Ready to merge")
	check(admin, "POST", "deployments/pulls/3/merge", "", 409, "GitHub refused: Base branch was modified")
	check(user, "GET", "health", "", 200, `"selected":"sixHours"`)
	check(user, "GET", "health?window=hour", "", 200, `"title":"Services up","value":"1/1"`)
	check(user, "GET", "health?window=year", "", 400, "not available")
	check(widget, "GET", "health", "", 403, "")
	check(user, "GET", "health/hosts/lab?window=hour", "", 200, `"title":"Host healthy"`)
	check(user, "GET", "health/hosts/other", "", 200, "Host unavailable")
	check(user, "GET", "logs?window=hour", "", 200, "hello")
	check(widget, "GET", "logs?window=hour", "", 403, "")
	check(user, "GET", "logs?window=year", "", 400, "not available")
	check(user, "GET", "logs?level=loud", "", 400, "not available")
	check(user, "GET", "logs?search=other", "", 200, "Nothing matches these filters")
	exerciseDownloads(check, user, widget)
	exerciseLibrary(check, user, widget)
	exerciseCatalogue(check, user, widget)
	exerciseSearch(check, user, widget, admin)
}

func exerciseDownloads(check func(string, string, string, string, int, string), user, widget string) {
	const page = "media/downloads"
	const item = page + "/items/0123456789012345678901234567890123456789"
	check(widget, "GET", page, "", 403, "")
	check(widget, "POST", page+"/all/pause", "", 403, "")
	check(user, "GET", page, "", 200, `"active":{"heading":"Downloading","items":[`)
	check(user, "GET", page, "", 200, `"label":"Retry tracker","path":"`+item+`/retry"`)
	check(user, "POST", page+"/all/pause", "", 204, "")
	check(user, "GET", page, "", 200, `"label":"Resume","path":"`+item+`/resume"`)
	check(user, "POST", item+"/retry", "", 400, "no longer possible")
	for _, path := range []string{"/all/remove", "/all/remove-with-files", "/items/all/remove-with-files", "/items/all/pause", "/speeds/fast"} {
		check(user, "POST", page+path, "", 400, "message")
	}
	check(user, "POST", page+"/speeds/alternative", "", 204, "")
	check(user, "POST", page+"/speeds/normal/download", `{"value":20}`, 409, "Speed mode changed")
	check(user, "POST", page+"/speeds/alternative/download", `{}`, 400, "")
	check(user, "POST", page+"/speeds/alternative/download", `{"value":-1}`, 400, "")
	check(user, "POST", page+"/speeds/alternative/download", `{"value":2097152}`, 400, "")
	check(user, "POST", page+"/speeds/alternative/download", `{"value":30}`, 204, "")
	check(user, "GET", page, "", 200, "Current limit · 30 KiB/s")
	check(user, "POST", page+"/all/resume", "", 204, "")
	check(user, "POST", page+"/speeds/normal", "", 204, "")
}

func exerciseLibrary(check func(string, string, string, string, int, string), user, widget string) {
	check(widget, "GET", "media/library", "", 403, "")
	check(user, "GET", "media/library", "", 200, `"title":"Arrival"`)
	check(user, "GET", "media/library", "", 200, `"url":"https://app.plex.tv/desktop/#!/server/home/details?key=%2Flibrary%2Fmetadata%2F1"`)
	check(user, "GET", "media/library", "", 200, `"artwork":"media/library/artwork/1-12"`)
	check(user, "GET", "media/library/artwork/1-12", "", 200, "poster")
	check(user, "GET", "media/library/artwork/1-13", "", 502, "Could not load")
	check(user, "GET", "media/library/artwork/identity", "", 400, "")
	check(user, "GET", "media/sign-in", "", 200, "Continue with Plex")
	check(user, "POST", "media/sign-in", "", 200, "code=sample")
	check(user, "GET", "media/sign-in/42", "", 200, `"token":"library"`)
	check(user, "GET", "media/sign-in/43", "", 410, "expired")
	check(user, "GET", "media/sign-in/x", "", 400, "Start again")
}

func exerciseCatalogue(check func(string, string, string, string, int, string), user, widget string) {
	check(widget, "GET", "media/requests", "", 403, "")
	check(user, "GET", "media/discover", "", 200, `"path":"media/discover/popular/movie"`)
	check(user, "GET", "media/search?query=arrival", "", 200, `"path":"media/titles/movie/42"`)
	check(user, "GET", "media/match/movie?name=ARRIVAL", "", 200, `"path":"media/titles/movie/42"`)
	check(user, "GET", "media/match/tv?name=Arrival", "", 200, "{}")
	check(user, "GET", "media/library", "", 200, `"match":"media/match/movie?name=Arrival"`)
	check(user, "GET", "media/titles/movie/42", "", 200, `"path":"media/titles/movie/42/request"`)
	check(user, "GET", "media/titles/movie/42/card", "", 200, `"title":"Arrival"`)
	check(user, "GET", "media/titles/person/42", "", 400, "")
	check(user, "GET", "media/titles/movie/0", "", 400, "")
	check(user, "POST", "media/titles/movie/42/request", `{"seasons":[]}`, 400, "")
	check(user, "POST", "media/titles/movie/42/request", `{}`, 204, "")
	check(user, "GET", "media/requests", "", 200, `"path":"media/titles/movie/42?request=1"`)
	check(user, "GET", "media/activity", "", 200, `"view":"media.downloads","title":"Downloads"`)
	check(widget, "GET", "media/activity", "", 403, "")
	check(user, "GET", "media/requests?scope=all", "", 403, "permission")
	check(user, "GET", "media/requests?status=unknown", "", 400, "")
	check(user, "POST", "media/session", `{"token":"library"}`, 204, "")
	check(user, "POST", "media/session", `{}`, 400, "")
	for _, path := range []string{"seerr/request", "plex/arrivals", "qbittorrent/queue"} {
		check(user, "GET", path, "", 403, "")
	}
}

func exerciseSearch(check func(string, string, string, string, int, string), user, widget, admin string) {
	const film, series = "media/titles/movie/42", "media/titles/tv/8"
	const season = "media/search/tv/5/seasons/1"
	check(admin, "GET", series, "", 200, `"search":"`+series+`/search"`)
	for _, key := range []string{user, widget} {
		check(key, "GET", film+"/search", "", 403, "")
		check(key, "GET", season, "", 403, "")
		check(key, "POST", season, "", 403, "")
	}
	check(admin, "GET", film+"/search", "", 200, `"path":"media/search/movie/5"`)
	check(admin, "GET", series+"/search", "", 200, `"title":"Season 1","state":{"label":"1 of 2"},"path":"`+season+`"`)
	check(admin, "GET", season, "", 200, `"number":"2","title":"Second","state":{"label":"Missing","tone":"warning"}`)
	check(admin, "POST", "media/search/movie/5", "", 200, `"next":"media/search/movie/progress/1"`)
	check(admin, "GET", "media/search/movie/progress/1", "", 200, "Found a release")
	check(admin, "POST", "media/search/tv/5", "", 200, `"next":"media/search/tv/progress/1"`)
	check(admin, "POST", season, "", 200, `"next":"media/search/tv/progress/2"`)
	check(admin, "GET", "media/search/tv/progress/2", "", 200, "Nothing suitable was found.")
	check(admin, "POST", "media/search/tv/5/episodes/12", "", 200, "Searching")
	check(admin, "GET", "media/search/tv/progress/9", "", 409, "")
	check(admin, "GET", "media/search/movie/5/seasons/1", "", 400, "")
	check(admin, "POST", "media/search/person/5", "", 404, "")
	check(admin, "POST", "media/search/tv/0", "", 400, "")
	exerciseReleases(check, user, admin)
}

func exerciseReleases(check func(string, string, string, string, int, string), user, admin string) {
	const film = "media/search/movie/5/releases"
	check(user, "POST", film, "", 403, "")
	check(user, "GET", "media/releases/movie/1", "", 403, "")
	check(user, "POST", "media/deliveries/movie/70/replace", "", 403, "")
	check(admin, "POST", film, "", 200, `"next":"media/releases/movie/`)
	check(admin, "POST", "media/search/tv/5/releases", "", 400, "")
	check(admin, "GET", "media/releases/movie/999", "", 409, "out of date")
	check(admin, "POST", "media/releases/movie/999/0", "", 409, "out of date")
	check(admin, "GET", "media/titles/movie/42/search", "", 200, `"title":"Bad.Release","detail":"50% downloaded","name":"Bad.Release","notes":["Stalled"]`)
	check(admin, "POST", "media/deliveries/movie/70/replace", "", 200, `"next":"media/search/movie/progress/1"`)
	// Both episodes came from one release, so the whole season is searched again.
	check(admin, "POST", "media/deliveries/tv/70/replace", "", 200, `"next":"media/search/tv/progress/2"`)
	check(admin, "POST", "media/deliveries/tv/72/replace", "", 409, "")
	// Nothing is deleted if no search can follow.
	check(admin, "POST", "media/deliveries/tv/80/replace", "", 400, "")
	check(admin, "GET", "media/downloads", "", 200, `"stuck":{"rows":[{"title":"Odd.Release"`)
	check(admin, "GET", "media/downloads", "", 200, `"notes":["Title mismatch","Sample",`)
	check(admin, "GET", "media/activity", "", 200, "attention")
	check(user, "GET", "media/activity", "", 200, `"detail":"1 active"`)
}
