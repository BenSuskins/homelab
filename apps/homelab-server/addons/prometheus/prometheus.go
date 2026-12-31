package prometheus

import (
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/health"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// Definition puts Prometheus behind the health port.
func Definition(products *health.Products, areas ...*addon.Area) addon.Definition {
	return addon.Definition{
		ID:    "prometheus",
		Areas: areas,
		Views: []addon.View{
			{Name: "services", Tab: "health"},
			{Name: "hosts", Tab: "health", Options: addon.Options{"limit": addon.Limit}},
			{Name: "health", Widget: true},
		},
		Configure: addon.Service(func(connection addon.Connection) []addon.Operation {
			products.UseMonitor(monitor{client{connection}})
			return nil
		}),
	}
}

var metrics = map[string]string{
	"memory":   "1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)",
	"disk":     `1 - (node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"})`,
	"load":     "node_load1",
	"services": `gatus_results_endpoint_success or up{job="gatus"}`,
}

type client struct{ addon.Connection }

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
