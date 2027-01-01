package addontest_test

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/addons/loki"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/logs"
	logsapi "github.com/BenSuskins/homelab/apps/homelab-server/internal/logs/httpapi"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addontest"
	"github.com/go-chi/chi/v5"
	"go.yaml.in/yaml/v4"
)

type failingCloseBody struct{ *strings.Reader }

func (failingCloseBody) Close() error { return errors.New("close failed") }

func TestInMemoryReportsRequestBodyCloseFailure(test *testing.T) {
	request := httptest.NewRequest(http.MethodPost, "/", nil)
	request.Body = failingCloseBody{strings.NewReader("body")}
	transport := addontest.InMemory{Service: http.HandlerFunc(func(http.ResponseWriter, *http.Request) {})}
	if _, err := transport.RoundTrip(request); err == nil {
		test.Fatal("expected request body close error")
	}
}

func TestSwapDuringLogQuery(test *testing.T) {
	var config yaml.Node
	if err := yaml.Unmarshal([]byte("enabled: true\nurl: https://logs.example.org"), &config); err != nil {
		test.Fatal(err)
	}
	sources := new(logs.Products)
	area := logsapi.Area(sources)
	integration, err := loki.Definition(area, sources).Configure(*config.Content[0])
	if err != nil {
		test.Fatal(err)
	}

	// Replace the provider before the same operation fetches its label lists.
	var binding *addontest.Switch
	initial := http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		if request.URL.Path == "/loki/api/v1/query_range" {
			if err := binding.Swap(addontest.InMemory{Service: http.NotFoundHandler()}); err != nil {
				test.Fatal(err)
			}
		}
		addontest.Loki{Line: "before"}.ServeHTTP(response, request)
	})
	integration, binding = addontest.Bind(integration, addontest.InMemory{Service: initial})
	routes := chi.NewRouter()
	integration.Operations(addon.Connection{Origin: integration.Origin})
	for _, operation := range area.Operations {
		routes.HandleFunc(operation.Pattern, operation.Handle)
	}
	query := func() *httptest.ResponseRecorder {
		response := httptest.NewRecorder()
		routes.ServeHTTP(response, httptest.NewRequest("GET", "/v1/logs?window=hour", nil))
		return response
	}
	first := query()
	if first.Code != 200 || !strings.Contains(first.Body.String(), `"value":"lab"`) ||
		!strings.Contains(first.Body.String(), `"value":"app"`) {
		test.Fatalf("provider changed in flight: %s", first.Body)
	}
	if next := query(); next.Code != 502 {
		test.Errorf("replacement ignored: %d", next.Code)
	}
}
