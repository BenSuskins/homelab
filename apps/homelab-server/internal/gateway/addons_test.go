package gateway

import (
	"net/http"
	"net/http/httptest"
	"net/url"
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
	providers := map[string]http.Handler{
		"github":      &addontest.GitHub{},
		"seerr":       &addontest.Seerr{},
		"qbittorrent": &addontest.Queue{},
		"prometheus":  addontest.Prometheus{Host: "lab"},
		"plex":        addontest.Plex{Title: "Arrival"},
		"loki":        addontest.Loki{Line: "hello"},
	}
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
	check(user, "GET", "seerr/picks", "", 200, "[]")
	if !historyRead {
		test.Fatal("Plex swap did not reach personal picks")
	}

	logs := switches["loki"]
	if err := logs.Swap(addontest.InMemory{Service: http.NotFoundHandler()}); err != nil {
		test.Fatal(err)
	}
	check(user, "GET", "loki/logs?seconds=3600", "", 502, "")
	var readers sync.WaitGroup
	for range 20 {
		if err := logs.Swap(addontest.InMemory{Service: providers["loki"]}); err != nil {
			test.Fatal(err)
		}
		readers.Go(func() { check(user, "GET", "loki/logs?seconds=3600", "", 200, "hello") })
	}
	readers.Wait()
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
	if strings.HasPrefix(path, "media/") {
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
	check(user, "POST", "github/dispatch/update.yml", "", 403, "")
	check(admin, "POST", "github/dispatch/update.yml", "", 204, "")
	check(user, "GET", "github/runs/update.yml?limit=1", "", 200, "queued")
	check(widget, "GET", "prometheus/services", "", 200, "web")
	check(user, "GET", "prometheus/dashboard/hour", "", 200, "0.25")
	check(user, "GET", "loki/logs?seconds=3600", "", 200, "hello")
	check(widget, "GET", "loki/logs?seconds=3600", "", 403, "")
	check(user, "POST", "plex/login", "", 200, "code=sample")
	check(user, "GET", "plex/login/42", "", 200, `"token":"library"`)
	check(user, "GET", "plex/arrivals", "", 200, "Arrival")
	check(
		user,
		"GET",
		"seerr/request?kind=all&status=all&offset=0&scope=mine",
		"",
		200,
		`"canManageRequests":false`,
	)
	check(user, "POST", "seerr/request", `{"kind":"movie","id":42}`, 200, "pending")
	check(user, "GET", "seerr/request?kind=all&status=all&offset=0&scope=mine", "", 200, "pending")
	check(user, "GET", "seerr/request?kind=all&status=all&offset=0&scope=all", "", 403, "")
	exerciseDownloads(check, user, widget)
	exerciseLibrary(check, user, widget)
	exerciseCatalogue(check, user, widget)
	const commands = "qbittorrent/commands"
	check(user, "GET", "qbittorrent/queue", "", 200, "Stalled")
	check(user, "POST", commands, `{"action":"pause","all":true}`, 204, "")
	check(user, "GET", "qbittorrent/queue", "", 200, `"stopped":true`)
	check(user, "POST", commands, `{"action":"deleteFiles","id":"all"}`, 400, "")
	check(user, "POST", commands, `{"action":"deleteFiles","all":true}`, 400, "")
	check(user, "POST", commands, `{"action":"pause"}`, 400, "")
	check(user, "POST", commands, `{"action":"setLimit","kib":20,"turtle":false}`, 400, "")
	check(user, "POST", commands, `{"action":"setMode","turtle":true}`, 204, "")
	check(
		user,
		"POST",
		commands,
		`{"action":"setLimit","direction":"download","kib":20,"turtle":false}`,
		409,
		"",
	)
	check(
		user,
		"POST",
		commands,
		`{"action":"setLimit","direction":"download","kib":20,"turtle":true}`,
		204,
		"",
	)
	check(user, "GET", "qbittorrent/limits", "", 200, "20480")
	check(user, "POST", commands, `{"action":"resume","all":true}`, 204, "")
	check(user, "POST", commands, `{"action":"setMode","turtle":false}`, 204, "")
}

func exerciseDownloads(check func(string, string, string, string, int, string), user, widget string) {
	const page = "media/downloads"
	const item = page + "/items/0123456789012345678901234567890123456789"
	check(widget, "GET", page, "", 403, "")
	check(widget, "POST", page+"/all/pause", "", 403, "")
	check(user, "GET", page, "", 200, `"heading":"qBittorrent"`)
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
	check(user, "GET", "media/requests?scope=all", "", 403, "permission")
	check(user, "GET", "media/requests?status=unknown", "", 400, "")
	check(user, "POST", "media/session", `{"token":"library"}`, 204, "")
	check(user, "POST", "media/session", `{}`, 400, "")
}
