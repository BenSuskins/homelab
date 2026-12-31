// Package httpapi offers deployments to the app. It decides the wording, the buttons and
// the tones, so that the app only draws what it receives.
package httpapi

import (
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"strconv"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/deployments"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

// Area holds every deployment route.
func Area(desk *deployments.Desk) *addon.Area {
	routes := api{desk}
	return &addon.Area{ID: "deployments", Operations: []addon.Operation{
		{
			Pattern:  "GET /v1/widgets/deployments",
			Audience: addon.MembersAndWidgets, Handle: routes.handle(routes.widget(workflowFace)),
		},
		{
			Pattern:  "GET /v1/widgets/pulls",
			Audience: addon.MembersAndWidgets, Handle: routes.handle(routes.widget(pullFace)),
		},
		{Pattern: "GET /v1/deployments", Audience: addon.Members, Handle: routes.handle(routes.board)},
		{Pattern: "GET /v1/deployments/pulls/{number}", Audience: addon.Members, Handle: routes.handle(routes.pull)},
		{
			Pattern:  "POST /v1/deployments/workflows/{file}/start",
			Audience: addon.Administrators, Handle: routes.handle(routes.start),
		},
		{
			Pattern:  "POST /v1/deployments/runs/{number}/cancel",
			Audience: addon.Administrators, Handle: routes.handle(routes.cancel),
		},
		{
			Pattern:  "POST /v1/deployments/pulls/{number}/merge",
			Audience: addon.Administrators, Handle: routes.handle(routes.merge),
		},
	}}
}

type api struct{ desk *deployments.Desk }

// handle writes the page that next returns. Without one, the work is done and there is nothing to show.
func (a api) handle(next func(request *http.Request, now time.Time) (any, error)) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		forge := a.desk.Forge()
		if forge == nil {
			write(response, http.StatusNotFound, screen.Failure{Message: "This server does not offer deployments."})
			return
		}
		page, err := next(request, time.Now())
		var refusal deployments.Refusal
		switch {
		case errors.As(err, &refusal):
			write(response, http.StatusConflict, screen.Failure{Message: refusal.Reason})
		case err != nil:
			write(response, http.StatusBadGateway, screen.Failure{Message: forge.Name() + " is unavailable."})
		case page == nil:
			response.WriteHeader(http.StatusNoContent)
		default:
			write(response, http.StatusOK, page)
		}
	}
}

func (a api) board(request *http.Request, now time.Time) (any, error) {
	board, err := a.desk.Read(request.Context(), now)
	if err != nil {
		return nil, err
	}
	return viewer{addon.IsAdministrator(request.Context()), now, a.desk.Forge()}.board(board), nil
}

func (a api) pull(request *http.Request, now time.Time) (any, error) {
	number, err := strconv.Atoi(request.PathValue("number"))
	if err != nil {
		return nil, err
	}
	found, err := a.desk.Forge().Describe(request.Context(), number)
	if err != nil {
		return nil, err
	}
	return viewer{addon.IsAdministrator(request.Context()), now, a.desk.Forge()}.pull(found), nil
}

func (a api) start(request *http.Request, now time.Time) (any, error) {
	return nil, a.desk.Start(request.Context(), request.PathValue("file"), now)
}

func (a api) cancel(request *http.Request, now time.Time) (any, error) {
	run, err := strconv.ParseInt(request.PathValue("number"), 10, 64)
	if err != nil {
		return nil, err
	}
	return nil, a.desk.Cancel(request.Context(), run, now)
}

func (a api) merge(request *http.Request, now time.Time) (any, error) {
	number, err := strconv.Atoi(request.PathValue("number"))
	if err != nil {
		return nil, err
	}
	return nil, a.desk.Merge(request.Context(), number, now)
}

func write(response http.ResponseWriter, status int, value any) {
	response.Header().Set("Content-Type", "application/json")
	response.WriteHeader(status)
	if err := json.NewEncoder(response).Encode(value); err != nil {
		slog.Error("write deployment response failed")
	}
}
