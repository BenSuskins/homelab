package loki

import (
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func Definition() addon.Definition {
	return addon.Definition{
		ID: "loki",
		Views: []addon.View{
			{Name: "logs", Tab: "health"},
		},
		Configure: addon.Service(operations),
	}
}

func operations(connection addon.Connection) []addon.Operation {
	var routes []addon.Operation
	for _, route := range []string{"query_range", "tail", "label/host/values", "label/container/values"} {
		routes = append(routes, addon.Operation{
			Pattern: "GET /v1/addons/loki/" + route, Audience: addon.Members,
			Handle: func(response http.ResponseWriter, request *http.Request) {
				params := upstream.Params(request, "start", "end", "limit")
				if route == "query_range" || route == "tail" {
					params.Set("query", selector(request.URL.Query()))
				}
				outbound := upstream.Request{
					Origin:    connection.Origin,
					Path:      "/loki/api/v1/" + route,
					Query:     params,
					WebSocket: route == "tail",
				}
				outbound.Send(response, request, connection.Transport)
			},
		})
	}
	return routes
}

func selector(filters url.Values) string {
	var labels []string
	for _, name := range []string{"host", "container"} {
		if value := filters.Get(name); value != "" {
			labels = append(labels, name+"="+strconv.Quote(value))
		}
	}
	if len(labels) == 0 {
		return `{container=~".+"}`
	}
	return "{" + strings.Join(labels, ", ") + "}"
}
