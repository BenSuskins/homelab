package gateway

import (
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/session"
	"github.com/go-chi/chi/v5"
)

func TestPathValuesAreDecoded(test *testing.T) {
	router := chi.NewRouter()
	var host string
	router.With(decodePathValues).Get("/hosts/{host}", func(_ http.ResponseWriter, request *http.Request) {
		host = request.PathValue("host")
	})
	for path, want := range map[string]string{
		"/hosts/lab":           "lab",
		"/hosts/lab%3A9100":    "lab:9100",
		"/hosts/living%20room": "living room",
		"/hosts/a%2Fb":         "a/b",
	} {
		host = ""
		router.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", path, nil))
		if host != want {
			test.Errorf("%s: got %q, want %q", path, host, want)
		}
	}
}

func TestRoutingAnswers(test *testing.T) {
	gateway, _ := fixture(test)
	handler := gateway.routes()
	reader, _, err := gateway.sessions.Start(session.Identity{Groups: []string{"household"}}, "")
	if err != nil {
		test.Fatal(err)
	}
	for _, testCase := range []struct {
		method, path, key string
		status            int
	}{
		{"HEAD", "/v1/bootstrap", "", http.StatusOK},
		{"POST", "/v1/bootstrap", "", http.StatusMethodNotAllowed},
		{"GET", "/v1/missing", reader, http.StatusNotFound},
		{"GET", "/v1/addons/github/old", "", http.StatusUnauthorized},
		{"GET", "/v1/addons/github/old", reader, http.StatusForbidden},
	} {
		response := request(handler, testCase.method, testCase.path, testCase.key, "")
		if response.Code != testCase.status {
			test.Errorf("%s %s: got %d, want %d", testCase.method, testCase.path, response.Code, testCase.status)
		}
		if response.Header().Get("Cache-Control") != "no-store" {
			test.Errorf("%s %s may be cached", testCase.method, testCase.path)
		}
	}
}
