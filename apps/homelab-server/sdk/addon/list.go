package addon

import (
	"encoding/json"
	"net/http"
)

// ListOperation gives a custom tab the same access checks as other operations.
func (view View) ListOperation(id string, connection Connection, options map[string]any) Operation {
	limit, _ := options["limit"].(int)
	return Operation{
		Pattern:  "GET /v1/views/" + id,
		Audience: Members,
		Handle: func(response http.ResponseWriter, request *http.Request) {
			rows, err := view.List(request.Context(), connection.Origin, connection.Secret)
			if err != nil {
				response.WriteHeader(http.StatusBadGateway)
				return
			}
			if limit > 0 && len(rows) > limit {
				rows = rows[:limit]
			}
			if rows == nil {
				rows = []Item{}
			}
			response.Header().Set("Content-Type", "application/json")
			json.NewEncoder(response).Encode(rows)
		},
	}
}
