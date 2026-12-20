package prometheus

import (
	"net/http"
	"net/url"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func Definition() addon.Definition {
	return addon.Definition{
		ID: "prometheus",
		Views: []addon.View{
			{Name: "summary", Tab: "home", Options: "refresh_interval"},
			{Name: "services", Tab: "health"},
			{Name: "hosts", Tab: "health", Options: "limit"},
			{Name: "health", Widget: true},
		},
		Configure: addon.Service(operations),
	}
}

var metrics = map[string]string{
	"memory":   "1 - (node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes)",
	"disk":     `1 - (node_filesystem_avail_bytes{mountpoint="/"} / node_filesystem_size_bytes{mountpoint="/"})`,
	"load":     "node_load1",
	"down":     "sum(1 - gatus_results_endpoint_success)",
	"services": `gatus_results_endpoint_success or up{job="gatus"}`,
	"success":  "gatus_results_endpoint_success",
}

func operations(connection addon.Connection) []addon.Operation {
	return []addon.Operation{
		{
			Pattern:  "GET /v1/addons/prometheus/current",
			Audience: addon.MembersAndWidgets,
			Handle:   query(connection, false),
		},
		{
			Pattern:  "GET /v1/addons/prometheus/history",
			Audience: addon.Members,
			Handle:   query(connection, true),
		},
	}
}

func query(connection addon.Connection, history bool) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		metric := request.URL.Query().Get("metric")
		expression := metrics[metric]
		outbound := upstream.Request{Origin: connection.Origin, Path: "/api/v1/query", Query: url.Values{}}
		if history {
			outbound.Path = "/api/v1/query_range"
			outbound.Query = upstream.Params(request, "start", "end", "step")
			interval := map[string]string{"30": "2m", "180": "5m", "720": "15m", "5400": "1h"}[outbound.Query.Get("step")]
			if interval == "" {
				response.WriteHeader(400)
				return
			}
			if metric == "cpu" {
				expression = `1 - avg by (host) (rate(node_cpu_seconds_total{mode="idle"}[` + interval + `]))`
			}
		}
		if expression == "" {
			response.WriteHeader(400)
			return
		}
		outbound.Query.Set("query", expression)
		outbound.Send(response, request, connection.Transport)
	}
}
