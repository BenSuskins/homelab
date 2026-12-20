package gateway

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/access"
	"golang.org/x/oauth2"
	"reflect"
)

func fixture(t *testing.T) (*server, []byte) {
	t.Helper()
	for _, name := range []string{"AUTHELIA_CLIENT_SECRET", "GITHUB_TOKEN", "QBITTORRENT_API_KEY"} {
		t.Setenv(name, "sensitive-"+name)
	}
	data, err := os.ReadFile("../../config.example.yml")
	if err != nil {
		t.Fatal(err)
	}
	c, err := Load(data)
	if err != nil {
		t.Fatal(err)
	}
	return &server{config: c}, data
}

func request(h http.Handler, method, path, key, body string) *httptest.ResponseRecorder {
	r := httptest.NewRequest(method, path, strings.NewReader(body))
	r.Header.Set("Authorization", "Bearer "+key)
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w
}

func TestConfig(t *testing.T) {
	s, data := fixture(t)
	for _, change := range [][2]string{{"  plex:", "  github:"}, {"  seerr:", "  unregistered:"}, {"github.activity", "loki.logs"}, {"enabled: true", "token: secret"}, {"update.yml", "../bad.yml"}, {"https://auth", "http://auth"}} {
		if _, err := Load([]byte(strings.Replace(string(data), change[0], change[1], 1))); err == nil {
			t.Errorf("accepted %v", change)
		}
	}
	g := s.config.Groups
	if g.Role(nil) != access.Denied || g.Role([]string{"household"}) != access.User || g.Role([]string{"household", "operators"}) != access.Admin {
		t.Fatal("unexpected roles")
	}
}
func TestHandoffAndLogout(t *testing.T) {
	s, _ := fixture(t)
	h := s.routes()
	if request(h, "GET", "/v1/manifest", "", "").Code != 401 {
		t.Fatal("anonymous access")
	}
	v := oauth2.GenerateVerifier()
	g := grant{groups: []string{"household"}, role: access.User, challenge: oauth2.S256ChallengeFromVerifier(v), expires: time.Now().Add(time.Minute)}
	code := s.codes.issue(g)
	exchange := func(code, v string) *httptest.ResponseRecorder {
		return request(h, "POST", "/v1/session", "", `{"code":"`+code+`","verifier":"`+v+`"}`)
	}
	if exchange(s.codes.issue(g), "wrong").Code != 401 {
		t.Fatal("wrong verifier accepted")
	}
	w := exchange(code, v)
	var out struct{ Token string }
	if json.Unmarshal(w.Body.Bytes(), &out) != nil || out.Token == "" || exchange(code, v).Code != 401 {
		t.Fatal("invalid or reusable handoff")
	}
	w = request(h, "GET", "/v1/manifest", out.Token, "")
	if w.Code != 200 || strings.Contains(w.Body.String(), "sensitive") || strings.Contains(w.Body.String(), "http://") || !strings.Contains(w.Body.String(), `"isAdmin":false`) {
		t.Fatal("manifest exposure")
	}
	if request(h, "DELETE", "/v1/session", out.Token, "").Code != 204 || request(h, "GET", "/v1/manifest", out.Token, "").Code != 401 {
		t.Fatal("revocation failed")
	}
}
func TestProviderBoundary(t *testing.T) {
	s, _ := fixture(t)
	github := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer sensitive-GITHUB_TOKEN" {
			t.Error("credential mismatch")
		}
		b, _ := io.ReadAll(r.Body)
		switch r.URL.Path {
		case "/graphql":
			if strings.Contains(string(b), "mutation") || !strings.Contains(string(b), "mergeable") {
				t.Error("arbitrary query or missing mergeability")
			}
		case "/repos/example/infrastructure/actions/workflows/update.yml/dispatches":
			if string(b) != `{"ref":"main","inputs":{"env":"test"}}` {
				t.Errorf("bad dispatch %s", b)
			}
		default:
			t.Error("unexpected path", r.URL.Path)
		}
		w.Header().Set("Set-Cookie", "secret=x")
		w.WriteHeader(200)
	}))
	defer github.Close()
	s.config.Addons[0].URL = github.URL
	h := s.routes()
	issue := func(role access.Role) string {
		group := "household"
		if role == access.Admin {
			group = "operators"
		}
		key, _, err := s.sessions.start(grant{groups: []string{group}})
		if err != nil {
			t.Fatal(err)
		}
		return key
	}
	read, write := issue(access.User), issue(access.Admin)
	const dispatch = "/actions/workflows/update.yml/dispatches"
	for _, tc := range []struct {
		method, path, key, body string
		status                  int
	}{
		{"POST", dispatch, read, "", 403}, {"POST", dispatch, write, `{"ref":"other"}`, 400},
		{"POST", dispatch, write, `{"ref":"main","inputs":{"env":"test"}}`, 200},
		{"POST", "/graphql", read, `{"query":"mutation{}"}`, 200},
		{"GET", "/repos/evil/other/pulls/1", write, "", 403},
		{"POST", "/actions/workflows/unknown.yml/dispatches", write, "", 400},
		{"POST", "/actions/runs/1/cancel", read, "", 403},
		{"PUT", "/pulls/3/merge", read, "", 403},
	} {
		w := request(h, tc.method, "/v1/addons/github"+tc.path, tc.key, tc.body)
		if w.Code != tc.status || w.Header().Get("Set-Cookie") != "" {
			t.Errorf("%s got %d, expected %d", tc.path, w.Code, tc.status)
		}
	}
	for _, path := range []string{"prometheus/api/v1/admin/tsdb/delete_series"} {
		if request(h, "POST", "/v1/addons/"+path, read, "").Code != 403 {
			t.Fatal(path)
		}
	}
}

func TestUserMediaAndWidgetIsolation(t *testing.T) {
	s, _ := fixture(t)
	svc := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "" {
			t.Error("leaked bearer token")
		}
		if r.URL.Path == "/api/v2/torrents/pause" && r.Header.Get("X-API-Key") != "sensitive-QBITTORRENT_API_KEY" {
			t.Error("missing API key")
		}
		w.WriteHeader(201)
	}))
	defer svc.Close()
	for i := range s.config.Addons {
		s.config.Addons[i].URL = svc.URL
	}
	h := s.routes()
	user, widget, err := s.sessions.start(grant{groups: []string{"household"}})
	if err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{"seerr/api/v1/request", "qbittorrent/api/v2/torrents/pause"} {
		if request(h, "POST", "/v1/addons/"+path, user, "{}").Code != 201 {
			t.Fatal("user blocked", path)
		}
		if request(h, "POST", "/v1/addons/"+path, widget, "{}").Code != 403 {
			t.Fatal("widget allowed", path)
		}
	}
}

func TestLayoutAndSecrets(t *testing.T) {
	s, data := fixture(t)
	base, _, _ := strings.Cut(string(data), "layout:")
	defaults, err := Load([]byte(base))
	if err != nil || !reflect.DeepEqual(defaults.Layout, s.config.Layout) {
		t.Errorf("defaults differ: %v %+v", err, defaults.Layout)
	}
	example := base + "layout:\n  tabs:\n    home:\n      - view: github.activity\n        options: {limit: 3, show_duration: false}\n  widgets: []\n"
	c, err := Load([]byte(example))
	if err != nil || c.Layout.Tabs["home"][0].Options["limit"] != 3 || len(c.Layout.Widgets) != 0 {
		t.Fatal("options", err)
	}
	for _, bad := range []string{"limit: -1", "limit: true", "unknown: 1"} {
		if _, err := Load([]byte(strings.Replace(example, "limit: 3", bad, 1))); err == nil {
			t.Fatal(bad)
		}
	}
	t.Setenv("GITHUB_TOKEN", "")
	if _, err := Load(data); err == nil {
		t.Fatal("missing env var")
	}
	if _, err := Load([]byte(strings.Replace(base, "enabled: true", "enabled: false", 1))); err != nil {
		t.Fatal(err)
	}
}
