package prometheus

import (
	"encoding/json"
	"log/slog"
	"net/http"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/health"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// Definition offers the readings that Home and the widget still draw themselves,
// and puts Prometheus behind the health port for the Health screens.
func Definition(area *addon.Area, products *health.Products) addon.Definition {
	return addon.Definition{
		ID:   "prometheus",
		Area: area,
		Views: []addon.View{
			{Name: "summary", Tab: "home", Options: addon.Options{"refresh_interval": addon.RefreshInterval}},
			{Name: "services", Tab: "health"},
			{Name: "hosts", Tab: "health", Options: addon.Options{"limit": addon.Limit}},
			{Name: "health", Widget: true},
		},
		Configure: addon.Service(func(connection addon.Connection) []addon.Operation {
			products.UseMonitor(monitor{client{connection}})
			return operations(connection)
		}),
	}
}

var metrics = map[string]string{
	"memory":   "1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)",
	"disk":     `1 - (node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"})`,
	"load":     "node_load1",
	"down":     "sum(1 - gatus_results_endpoint_success)",
	"services": `gatus_results_endpoint_success or up{job="gatus"}`,
}

type client struct{ addon.Connection }

func operations(connection addon.Connection) []addon.Operation {
	provider := client{connection}
	return []addon.Operation{
		{
			Pattern:  "GET /v1/addons/prometheus/services",
			Audience: addon.MembersAndWidgets,
			Handle:   provider.services,
		},
		{
			Pattern:  "GET /v1/addons/prometheus/dashboard/{window}",
			Audience: addon.Members,
			Handle:   provider.dashboard,
		},
	}
}

type window struct {
	duration, step int64
	rate           string
}

var windows = map[string]window{
	"hour":     {3600, 30, "2m"},
	"sixHours": {21600, 180, "5m"},
	"day":      {86400, 720, "15m"},
	"week":     {604800, 5400, "1h"},
}

func (provider client) services(response http.ResponseWriter, request *http.Request) {
	snapshot, err := provider.snapshot(request.Context(), time.Now().Unix())
	if err != nil {
		response.WriteHeader(http.StatusBadGateway)
		return
	}
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(snapshot); err != nil {
		slog.Error("Failed to write JSON response")
	}
}

func (provider client) dashboard(response http.ResponseWriter, request *http.Request) {
	name := request.PathValue("window")
	selected, ok := windows[name]
	if !ok {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	end := time.Now().Unix()
	ctx := request.Context()
	current, err := provider.snapshot(ctx, end)
	if err != nil {
		response.WriteHeader(http.StatusBadGateway)
		return
	}
	history, err := provider.history(ctx, selected, end)
	if err != nil {
		response.WriteHeader(http.StatusBadGateway)
		return
	}
	history.Window = name
	current.Hosts = latestHosts(history, end)
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(map[string]any{"snapshot": current, "history": history}); err != nil {
		slog.Error("Failed to write JSON response")
	}
}
