package gateway

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/addons"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/access"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/session"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/sessionfile"
	"golang.org/x/oauth2"
)

func loadFixtureConfig(data []byte) (Config, error) {
	return Load(data, addons.Builtins)
}

func fixture(test *testing.T) (*server, []byte) {
	test.Helper()
	for _, name := range []string{"AUTHELIA_CLIENT_SECRET", "GITHUB_TOKEN", "QBITTORRENT_API_KEY", "SONARR_API_KEY", "RADARR_API_KEY"} {
		test.Setenv(name, "sensitive-"+name)
	}
	test.Setenv("HOMELAB_DATA_DIR", test.TempDir())
	data, err := os.ReadFile("../../config.example.yml")
	if err != nil {
		test.Fatal(err)
	}
	config, err := loadFixtureConfig(data)
	if err != nil {
		test.Fatal(err)
	}
	return &server{config: config, sessions: session.New(new(sessionfile.Store), nil, config.Groups, nil)}, data
}

func request(handler http.Handler, method, path, key, body string) *httptest.ResponseRecorder {
	incoming := httptest.NewRequest(method, path, strings.NewReader(body))
	incoming.Header.Set("Authorization", "Bearer "+key)
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, incoming)
	return response
}

func TestConfig(test *testing.T) {
	gateway, data := fixture(test)
	for _, change := range [][2]string{{"  plex:", "  github:"}, {"  seerr:", "  unregistered:"}, {"homelab.summary", "loki.logs"}, {"enabled: true", "token: secret"}, {"update.yml", "../bad.yml"}, {"https://auth", "http://auth"}} {
		if _, err := loadFixtureConfig([]byte(strings.Replace(string(data), change[0], change[1], 1))); err == nil {
			test.Errorf("accepted %v", change)
		}
	}
	handoff := gateway.config.Groups
	if handoff.Role(nil) != access.Denied || handoff.Role([]string{"household"}) != access.User ||
		handoff.Role([]string{"household", "operators"}) != access.Admin {
		test.Fatal("unexpected roles")
	}
}

func TestHandoffAndLogout(test *testing.T) {
	gateway, _ := fixture(test)
	handler := gateway.routes()
	if request(handler, "GET", "/v1/manifest", "", "").Code != 401 {
		test.Fatal("anonymous access")
	}
	verifier := oauth2.GenerateVerifier()
	handoff := grant{
		user:      session.Identity{Groups: []string{"household"}},
		challenge: oauth2.S256ChallengeFromVerifier(verifier),
		expires:   time.Now().Add(time.Minute),
	}
	code := gateway.codes.issue(handoff)
	exchange := func(code, verifier string) *httptest.ResponseRecorder {
		return request(handler, "POST", "/v1/session", "", `{"code":"`+code+`","verifier":"`+verifier+`"}`)
	}
	if exchange(gateway.codes.issue(handoff), "wrong").Code != 401 {
		test.Fatal("wrong verifier accepted")
	}
	response := exchange(code, verifier)
	var out struct{ Token string }
	if json.Unmarshal(response.Body.Bytes(), &out) != nil || out.Token == "" ||
		exchange(code, verifier).Code != 401 {
		test.Fatal("invalid or reusable handoff")
	}
	response = request(handler, "GET", "/v1/manifest", out.Token, "")
	if response.Code != 200 || strings.Contains(response.Body.String(), "sensitive") ||
		strings.Contains(response.Body.String(), "http://") ||
		!strings.Contains(response.Body.String(), `"isAdmin":false`) {
		test.Fatal("manifest exposure")
	}
	if request(handler, "DELETE", "/v1/session", out.Token, "").Code != 204 ||
		request(handler, "GET", "/v1/manifest", out.Token, "").Code != 401 {
		test.Fatal("revocation failed")
	}
}

func TestProviderBoundary(test *testing.T) {
	gateway, _ := fixture(test)
	github := httptest.NewServer(providerBoundaryHandler(test))
	defer github.Close()
	gateway.config.Addons[0].URL = github.URL
	handler := gateway.routes()
	issue := func(role access.Role) string {
		group := "household"
		if role == access.Admin {
			group = "operators"
		}
		key, _, err := gateway.sessions.Start(session.Identity{Groups: []string{group}}, "")
		if err != nil {
			test.Fatal(err)
		}
		return key
	}
	read, write := issue(access.User), issue(access.Admin)
	const start = "/deployments/workflows/update.yml/start"
	for _, testCase := range []struct {
		method, path, key, body string
		status                  int
	}{
		{"POST", start, read, "", 403},
		{"POST", start, write, `{"ref":"other"}`, 204},
		{"GET", "/deployments", read, "", 200},
		{"POST", "/addons/github/graphql", read, `{"query":"mutation{}"}`, 403},
		{"GET", "/addons/github/repos/evil/other/pulls/1", write, "", 403},
		{"POST", "/deployments/workflows/unknown.yml/start", write, "", 502},
		{"POST", "/deployments/runs/1/cancel", read, "", 403},
		{"POST", "/deployments/pulls/3/merge", read, "", 403},
	} {
		response := request(handler, testCase.method, "/v1"+testCase.path, testCase.key, testCase.body)
		if response.Code != testCase.status || response.Header().Get("Set-Cookie") != "" {
			test.Errorf("%s got %d, expected %d", testCase.path, response.Code, testCase.status)
		}
	}
	for _, path := range []string{"prometheus/api/v1/admin/tsdb/delete_series"} {
		if request(handler, "POST", "/v1/addons/"+path, read, "").Code != 403 {
			test.Fatal(path)
		}
	}
}

func TestUserMediaAndWidgetIsolation(test *testing.T) {
	gateway, _ := fixture(test)
	svc := httptest.NewServer(mediaIsolationHandler(test))
	defer svc.Close()
	for index := range gateway.config.Addons {
		gateway.config.Addons[index].URL = svc.URL
	}
	handler := gateway.routes()
	user, widget, err := gateway.sessions.Start(session.Identity{Groups: []string{"household"}}, "")
	if err != nil {
		test.Fatal(err)
	}
	for path, body := range map[string]string{"titles/movie/12/request": `{}`, "downloads/all/pause": ""} {
		if code := request(handler, "POST", "/v1/media/"+path, user, body).Code; code != 200 && code != 204 {
			test.Fatal("user blocked", path)
		}
		if request(handler, "POST", "/v1/media/"+path, widget, body).Code != 403 {
			test.Fatal("widget allowed", path)
		}
	}
}

func TestLayoutAndSecrets(test *testing.T) {
	gateway, data := fixture(test)
	base, _, _ := strings.Cut(string(data), "layout:")
	defaults, err := loadFixtureConfig([]byte(base))
	if err != nil || !reflect.DeepEqual(defaults.Layout, gateway.config.Layout) {
		test.Errorf("defaults differ: %v %+v", err, defaults.Layout)
	}
	example := base + "layout:\n  tabs:\n    home:\n      - view: media.my_requests\n        options: {limit: 3, hide_when_empty: false}\n  widgets: []\n"
	config, err := loadFixtureConfig([]byte(example))
	if err != nil || config.Layout.Tabs["home"][0].Options["limit"] != 3 || len(config.Layout.Widgets) != 0 {
		test.Fatal("options", err)
	}
	for _, bad := range []string{"limit: -1", "limit: true", "unknown: 1"} {
		if _, err := loadFixtureConfig([]byte(strings.Replace(example, "limit: 3", bad, 1))); err == nil {
			test.Fatal(bad)
		}
	}
	test.Setenv("GITHUB_TOKEN", "")
	if _, err := loadFixtureConfig(data); err == nil {
		test.Fatal("missing env var")
	}
	if _, err := loadFixtureConfig([]byte(strings.Replace(base, "enabled: true", "enabled: false", 1))); err != nil {
		test.Fatal(err)
	}
}

func TestServerBuildsQueriesAndSummaries(test *testing.T) {
	gateway, _ := fixture(test)
	service := httptest.NewServer(queriesHandler(test))
	defer service.Close()
	for index := range gateway.config.Addons {
		gateway.config.Addons[index].URL = service.URL
	}
	handler := gateway.routes()
	user, widget, err := gateway.sessions.Start(session.Identity{Groups: []string{"household"}}, "")
	if err != nil {
		test.Fatal(err)
	}
	for _, route := range []string{
		"health?window=sixHours&query=override",
		"logs?window=hour&host=lab%2Bone&container=quoted%22name&query=override",
	} {
		path := "/v1/" + route
		if request(handler, "GET", path, user, "").Code != 200 {
			test.Error("user denied", path)
		}
		if request(handler, "GET", path, widget, "").Code != 403 {
			test.Error("widget allowed", path)
		}
	}
	response := request(handler, "GET", "/v1/widgets/deployments?limit=5&branch=other", widget, "")
	if response.Code != 200 || !strings.Contains(response.Body.String(), `"detail":"running"`) {
		test.Error("invalid summary", response.Body.String())
	}
}

func TestRequiredGroups(test *testing.T) {
	gateway, data := fixture(test)
	for _, invalid := range []string{
		"", `user: "*"`, "user: operators",
		"allow_authenticated: true",
		"user: household\n    allow_authenticated: true",
	} {
		config := strings.Replace(string(data), "user: household", invalid, 1)
		if _, err := loadFixtureConfig([]byte(config)); err == nil {
			test.Errorf("accepted invalid group configuration %q", invalid)
		}
	}
	handler := gateway.routes()
	app, widget, err := gateway.sessions.Start(session.Identity{Groups: []string{"unrelated"}}, "")
	if err != nil {
		test.Fatal(err)
	}
	for _, token := range []string{app, widget} {
		response := request(handler, "GET", "/v1/manifest", token, "")
		if response.Code != http.StatusUnauthorized {
			test.Errorf("unexpected status for account outside both groups: %d", response.Code)
		}
	}
}

func TestAdminWidgetManifest(test *testing.T) {
	gateway, _ := fixture(test)
	app, widget, err := gateway.sessions.Start(session.Identity{Groups: []string{"operators"}}, "")
	if err != nil {
		test.Fatal(err)
	}
	handler := gateway.routes()
	for key, want := range map[string]bool{app: true, widget: false} {
		response := request(handler, "GET", "/v1/manifest", key, "")
		var manifest struct{ IsAdmin bool }
		if response.Code != 200 || json.Unmarshal(response.Body.Bytes(), &manifest) != nil ||
			manifest.IsAdmin != want {
			test.Errorf(
				"manifest for admin credential: got %d, isAdmin=%t, want %t",
				response.Code,
				manifest.IsAdmin,
				want,
			)
		}
	}
	if request(handler, "POST", "/v1/deployments/workflows/update.yml/start", widget, "").Code != 403 {
		test.Fatal("admin widget obtained write access")
	}
}

func writeTestResponse(test *testing.T, writer io.Writer, content string) {
	test.Helper()
	if _, err := io.WriteString(writer, content); err != nil {
		test.Error(err)
	}
}

func providerBoundaryHandler(test *testing.T) http.HandlerFunc {
	return func(response http.ResponseWriter, incoming *http.Request) {
		if incoming.Header.Get("Authorization") != "Bearer sensitive-GITHUB_TOKEN" {
			test.Error("credential mismatch")
		}
		payload, err := io.ReadAll(incoming.Body)
		if err != nil {
			test.Error(err)
			return
		}
		switch incoming.URL.Path {
		case "/graphql":
			defer writeTestResponse(test, response, `{"data":{"repository":{"pullRequests":{"nodes":[]}}}}`)
			if strings.Contains(string(payload), "mutation") ||
				!strings.Contains(string(payload), "mergeable") {
				test.Error("arbitrary query or missing mergeability")
			}
		case "/repos/example/infrastructure/actions/workflows/update.yml/runs",
			"/repos/example/infrastructure/actions/workflows/terraform.yml/runs",
			"/repos/example/infrastructure/actions/workflows/clean.yml/runs":
			defer writeTestResponse(test, response, `{"workflow_runs":[]}`)
		case "/repos/example/infrastructure/actions/workflows/update.yml/dispatches":
			response.WriteHeader(204)
			if string(payload) != `{"ref":"main"}` {
				test.Errorf("bad dispatch %s", payload)
			}
		default:
			test.Error("unexpected path", incoming.URL.Path)
		}
		response.Header().Set("Set-Cookie", "secret=x")
		response.WriteHeader(200)
	}
}

func mediaIsolationHandler(test *testing.T) http.HandlerFunc {
	return func(response http.ResponseWriter, incoming *http.Request) {
		if incoming.Header.Get("Authorization") != "" {
			test.Error("leaked bearer token")
		}
		if incoming.URL.Path == "/api/v2/app/version" {
			writeTestResponse(test, response, "v5.0.0")
			return
		}
		if incoming.URL.Path == "/api/v2/torrents/stop" &&
			incoming.Header.Get("X-API-Key") != "sensitive-QBITTORRENT_API_KEY" {
			test.Error("missing API key")
		}
		if incoming.URL.Path == "/api/v2/torrents/stop" {
			response.WriteHeader(200)
			return
		}
		writeTestResponse(test, response, `{"id":1,"status":1}`)
	}
}

func queriesHandler(test *testing.T) http.HandlerFunc {
	return func(response http.ResponseWriter, incoming *http.Request) {
		query := incoming.URL.Query()
		switch incoming.URL.Path {
		case "/api/v1/query":
			writeTestResponse(test, response, `{"status":"success","data":{"result":[]}}`)
		case "/api/v1/query_range":
			writeTestResponse(test, response, `{"status":"success","data":{"result":[]}}`)
			checkRangeQuery(test, query)
		case "/loki/api/v1/label/host/values", "/loki/api/v1/label/container/values":
			writeTestResponse(test, response, `{"status":"success","data":[]}`)
		case "/loki/api/v1/query_range":
			writeTestResponse(test, response, `{"status":"success","data":{"result":[]}}`)
			if query.Get("query") != `{host="lab+one", container="quoted\"name"}` {
				test.Error("unexpected selector", query)
			}
		case "/graphql":
			writeTestResponse(test, response, `{"data":{"repository":{"pullRequests":{"nodes":[]}}}}`)
		case "/repos/example/infrastructure/actions/workflows/terraform.yml/runs",
			"/repos/example/infrastructure/actions/workflows/clean.yml/runs":
			writeTestResponse(test, response, `{"workflow_runs":[]}`)
		case "/repos/example/infrastructure/actions/workflows/update.yml/runs":
			if query.Get("branch") != "main" || query.Get("per_page") != "20" {
				test.Error("unexpected workflow filters", query)
			}
			writeTestResponse(test,
				response,
				`{"workflow_runs":[{"id":3,"status":"in_progress","html_url":"https://example.org","updated_at":"2026-01-01T00:00:00Z"}]}`,
			)
		default:
			test.Errorf("unexpected route %s", incoming.URL)
		}
	}
}

func checkRangeQuery(test *testing.T, query url.Values) {
	test.Helper()
	if query.Get("step") != "180" || query.Get("query") == "override" {
		test.Error("unexpected range", query)
	}
	if !strings.Contains(query.Get("query"), "node_cpu") {
		return
	}
	if query.Get("query") != `1 - avg by (host) (rate(node_cpu_seconds_total{mode="idle"}[5m]))` {
		test.Error("unexpected CPU query", query)
	}
}
