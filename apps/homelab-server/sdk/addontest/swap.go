// Package addontest replaces outbound dependencies without changing the addon's
// registered routes, access policy or manifest.
package addontest

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"sync/atomic"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// InMemory adapts a fake service to the same port used by http.Transport.
// Unimplemented routes stay local. A miss never falls back to the network.
type InMemory struct{ Service http.Handler }

func (fake InMemory) RoundTrip(request *http.Request) (*http.Response, error) {
	if err := request.Context().Err(); err != nil {
		return nil, err
	}
	recorder := httptest.NewRecorder()
	fake.Service.ServeHTTP(recorder, request.Clone(request.Context()))
	if request.Body != nil {
		if err := request.Body.Close(); err != nil {
			return nil, err
		}
	}
	return recorder.Result(), nil
}

type Switch struct {
	build      func(addon.Connection) []addon.Operation
	connection addon.Connection
	active     atomic.Pointer[[]addon.Operation]
}

// Bind is called once when the application mounts its addon. Each incoming
// operation takes one snapshot, even if it makes several provider calls.
func Bind(integration addon.Integration, initial http.RoundTripper) (addon.Integration, *Switch) {
	binding := &Switch{build: integration.Operations}
	integration.Operations = func(connection addon.Connection) []addon.Operation {
		binding.connection = connection
		operations := binding.operations(initial)
		binding.active.Store(&operations)
		routes := make([]addon.Operation, len(operations))
		for index, operation := range operations {
			routes[index] = operation
			routes[index].Handle = func(response http.ResponseWriter, request *http.Request) {
				(*binding.active.Load())[index].Handle(response, request)
			}
		}
		return routes
	}
	return integration, binding
}

func (binding *Switch) operations(transport http.RoundTripper) []addon.Operation {
	connection := binding.connection
	connection.Transport = transport
	return binding.build(connection)
}

func (binding *Switch) Swap(transport http.RoundTripper) error {
	current := binding.active.Load()
	if current == nil || transport == nil {
		return fmt.Errorf("mount the addon and supply a transport before swapping")
	}
	next := binding.operations(transport)
	if len(next) != len(*current) {
		return fmt.Errorf("operation count changed")
	}
	for index, operation := range next {
		previous := (*current)[index]
		if previous.Pattern != operation.Pattern || previous.Audience != operation.Audience {
			return fmt.Errorf("operation %q changed", previous.Pattern)
		}
	}
	binding.active.Store(&next)
	return nil
}
