package addon

import (
	"encoding/json"
	"log/slog"
	"maps"
	"net/http"
)

// ComponentOperation gives a custom tab the same access checks as other operations.
func (view View) ComponentOperation(id string, connection Connection, options map[string]any) Operation {
	limit, _ := options["limit"].(int)
	return Operation{
		Pattern:  "GET /v1/views/" + id,
		Audience: Members,
		Handle: func(response http.ResponseWriter, request *http.Request) {
			rows, err := view.Components(request.Context(), connection, maps.Clone(options))
			if err != nil {
				response.WriteHeader(http.StatusBadGateway)
				return
			}
			if limit > 0 && len(rows) > limit {
				rows = rows[:limit]
			}
			if rows == nil {
				rows = []Component{}
			}
			response.Header().Set("Content-Type", "application/json")
			if err := json.NewEncoder(response).Encode(rows); err != nil {
				slog.ErrorContext(request.Context(), "write addon components")
			}
		},
	}
}
