// Package httpapi offers health to the app. It decides the wording, the numbers and the
// tones, so that the app only draws what it receives.
package httpapi

import (
	"encoding/json"
	"log/slog"
	"net/http"
	"slices"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/health"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

// Area holds every health route.
func Area(products *health.Products) *addon.Area {
	return &addon.Area{ID: "health", Operations: []addon.Operation{
		{Pattern: "GET /v1/health", Audience: addon.Members, Handle: read(products, presentOverview)},
		{Pattern: "GET /v1/health/hosts/{host}", Audience: addon.Members, Handle: read(products, presentHost)},
		{Pattern: "GET /v1/widgets/health", Audience: addon.MembersAndWidgets, Handle: widget(products)},
	}}
}

// read passes a fresh report to present. The path names the host, if there is one.
func read[Page any](
	products *health.Products, present func(report health.Report, host string, now time.Time) Page,
) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		monitor := products.Monitor()
		if monitor == nil {
			write(response, http.StatusNotFound, screen.Failure{Message: "This server does not offer health readings."})
			return
		}
		window := health.Window(request.URL.Query().Get(windowParameter))
		if window == "" {
			window = health.SixHours
		}
		if !slices.Contains(health.Windows, window) {
			write(response, http.StatusBadRequest, screen.Failure{Message: "That range is not available."})
			return
		}
		now := time.Now()
		report, err := health.Read(request.Context(), monitor, window)
		if err != nil {
			write(response, http.StatusBadGateway, screen.Failure{Message: monitor.Name() + " is unavailable."})
			return
		}
		write(response, http.StatusOK, present(report, request.PathValue("host"), now))
	}
}

func write(response http.ResponseWriter, status int, value any) {
	response.Header().Set("Content-Type", "application/json")
	response.WriteHeader(status)
	if err := json.NewEncoder(response).Encode(value); err != nil {
		slog.Error("write health response failed")
	}
}
