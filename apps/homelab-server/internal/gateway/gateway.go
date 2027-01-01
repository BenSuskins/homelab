package gateway

import (
	"errors"
	"net/http"
	"slices"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/observability"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/session"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/go-chi/chi/v5"
)

func (server *server) protectedRoutes(router chi.Router) {
	registered := map[string]bool{}
	mount := func(operation addon.Operation) {
		// The router would let the second one replace the first without a word.
		if registered[operation.Pattern] {
			panic("two operations use " + operation.Pattern)
		}
		registered[operation.Pattern] = true
		router.HandleFunc(operation.Pattern, server.authorize(operation.Audience, operation.Handle))
	}
	for _, instance := range server.config.Addons {
		connection := addon.Connection{
			Origin:    instance.URL,
			Secret:    instance.Token,
			Transport: observability.Default.Transport(instance.ID, upstream.Transport),
		}
		for _, operation := range instance.integration.Operations(connection) {
			mount(operation)
		}
	}
	for _, area := range server.config.areas() {
		for _, operation := range area.Operations {
			mount(operation)
		}
	}
	router.HandleFunc("GET /v1/manifest", server.authenticated(server.manifest))
	if server.events != nil {
		router.HandleFunc("GET /v1/events", server.authorize(addon.Members, server.feed))
	}
	router.HandleFunc("DELETE /v1/session", server.logout)
	router.HandleFunc(
		"/v1/addons/*",
		server.authorize(
			addon.Members,
			func(response http.ResponseWriter, _ *http.Request) { response.WriteHeader(http.StatusForbidden) },
		),
	)
}

func (config Config) areas() []*addon.Area {
	var areas []*addon.Area
	for _, instance := range config.Addons {
		for _, area := range instance.definition.Areas {
			if !slices.Contains(areas, area) {
				areas = append(areas, area)
			}
		}
	}
	return areas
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
			id := view.Identifier(instance.ID)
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
			if principal.Role.Permits(addon.Administrators, principal.Widget) {
				request = request.WithContext(addon.WithAdministrator(request.Context()))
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
