package gateway

import (
	"errors"
	"net/http"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/observability"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/session"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func (server *server) protectedRoutes() http.Handler {
	mux := http.NewServeMux()
	for _, instance := range server.config.Addons {
		connection := instance.connection()
		for _, operation := range instance.integration.Operations(connection) {
			mux.HandleFunc(operation.Pattern, server.authorize(operation.Audience, operation.Handle))
		}
	}
	mux.HandleFunc("GET /v1/manifest", server.authenticated(server.manifest))
	mux.HandleFunc("GET /v1/activity", server.authorize(addon.Members, server.activity()))
	mux.HandleFunc("DELETE /v1/session", server.logout)
	mux.HandleFunc(
		"/v1/addons/",
		server.authorize(
			addon.Members,
			func(response http.ResponseWriter, _ *http.Request) { response.WriteHeader(http.StatusForbidden) },
		),
	)
	return mux
}

func (instance Instance) connection() addon.Connection {
	return addon.Connection{
		Origin:    instance.URL,
		Secret:    instance.Token,
		Transport: observability.Default.Transport(instance.ID, upstream.Transport),
	}
}

func (instance Instance) withComponents(
	placements map[string]Placement,
) func(addon.Connection) []addon.Operation {
	return func(connection addon.Connection) []addon.Operation {
		var operations []addon.Operation
		if instance.integration.Operations != nil {
			operations = instance.integration.Operations(connection)
		}
		for _, view := range instance.definition.Views {
			id := instance.ID + "." + view.Name
			placement, visible := placements[id]
			if visible && view.Components != nil {
				operations = append(operations, view.ComponentOperation(id, connection, placement.Options))
			}
		}
		return operations
	}
}

func (server *server) manifest(response http.ResponseWriter, _ *http.Request, principal session.Principal) {
	respond(response, map[string]any{
		"addons":  server.config.Addons,
		"login":   principal.Login,
		"isAdmin": principal.Role.Permits(addon.Administrators, principal.Widget),
		"layout":  server.config.Layout,
		"name":    server.config.Name,
	})
}

func (server *server) authorize(audience addon.Audience, handler http.HandlerFunc) http.HandlerFunc {
	return server.authenticated(
		func(response http.ResponseWriter, request *http.Request, principal session.Principal) {
			if !principal.Role.Permits(audience, principal.Widget) {
				response.WriteHeader(http.StatusForbidden)
				return
			}
			handler(response, request)
		},
	)
}

func (server *server) authenticated(
	next func(http.ResponseWriter, *http.Request, session.Principal),
) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		key, ok := strings.CutPrefix(request.Header.Get("Authorization"), "Bearer ")
		if !ok {
			response.WriteHeader(http.StatusUnauthorized)
			return
		}
		principal, err := server.sessions.Authenticate(request.Context(), key)
		if err != nil {
			sessionError(response, err)
			return
		}
		next(response, request, principal)
	}
}

func (server *server) logout(response http.ResponseWriter, request *http.Request) {
	token, ok := strings.CutPrefix(request.Header.Get("Authorization"), "Bearer ")
	if !ok {
		response.WriteHeader(http.StatusUnauthorized)
		return
	}
	if err := server.sessions.Logout(token); err != nil {
		sessionError(response, err)
		return
	}
	response.WriteHeader(http.StatusNoContent)
}

func sessionError(response http.ResponseWriter, err error) {
	if errors.Is(err, session.ErrRevoked) {
		response.WriteHeader(http.StatusUnauthorized)
		return
	}
	response.WriteHeader(http.StatusServiceUnavailable)
}
