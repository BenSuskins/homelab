package github

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"slices"
	"strconv"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/deployments"
)

// forge adapts GitHub to the deployments port.
type forge struct{ client }

func (forge) Name() string { return "GitHub" }

func (f forge) Workflows() []string { return slices.Clone(f.settings.Workflows) }

func (f forge) WorkflowsURL() string { return "https://github.com/" + f.Repository + "/actions" }

func (f forge) Runs(ctx context.Context, workflow string, limit int) ([]deployments.Run, error) {
	found, err := f.recent(ctx, workflow, limit)
	if err != nil {
		return nil, err
	}
	runs := make([]deployments.Run, 0, len(found))
	for _, entry := range found {
		run := deployments.Run{ID: entry.ID, Status: deployments.Status(entry.status()), URL: entry.URL}
		if entry.Started != nil {
			run.Started = *entry.Started
		}
		// GitHub keeps stamping a run that hasn't finished.
		if !run.Status.Open() && entry.Updated != nil {
			run.Finished = *entry.Updated
		}
		runs = append(runs, run)
	}
	return runs, nil
}

func (f forge) PullRequests(ctx context.Context) ([]deployments.PullRequest, error) {
	nodes, err := f.open(ctx)
	if err != nil {
		return nil, err
	}
	pulls := make([]deployments.PullRequest, 0, len(nodes))
	for _, node := range nodes {
		created, err := time.Parse(time.RFC3339, node.CreatedAt)
		if err != nil {
			return nil, fmt.Errorf("GitHub sent an unknown date: %w", err)
		}
		pulls = append(pulls, deployments.PullRequest{
			Number: node.Number, Title: node.Title, Author: node.author(), URL: node.URL,
			Draft: node.Draft, Readiness: deployments.Readiness(node.readiness()), Created: created,
		})
	}
	return pulls, nil
}

func (f forge) Describe(ctx context.Context, number int) (deployments.Description, error) {
	var found struct {
		Number    int
		Title     string
		User      struct{ Login string }
		URL       string `json:"html_url"`
		State     string
		Draft     bool
		Mergeable *bool
		Created   time.Time `json:"created_at"`
		Body      string
		Base      struct{ Ref string }
	}
	if err := f.fetch(ctx, http.MethodGet, f.route("/pulls/", strconv.Itoa(number)), nil, &found); err != nil {
		return deployments.Description{}, err
	}
	readiness := deployments.Unknown
	if found.Mergeable != nil {
		readiness = deployments.Conflicting
		if *found.Mergeable {
			readiness = deployments.Mergeable
		}
	}
	author := pull{}
	author.Author.Login = found.User.Login
	return deployments.Description{
		PullRequest: deployments.PullRequest{
			Number: found.Number, Title: found.Title, Author: author.author(), URL: found.URL,
			Draft: found.Draft, Closed: found.State != "open", Readiness: readiness, Created: found.Created,
		},
		Body: found.Body, Base: found.Base.Ref,
	}, nil
}

func (f forge) Start(ctx context.Context, workflow string) error {
	return f.change(ctx, http.MethodPost, f.route("/actions/workflows/", workflow, "/dispatches"),
		map[string]string{"ref": f.Branch})
}

func (f forge) Cancel(ctx context.Context, run int64) error {
	return f.change(ctx, http.MethodPost, f.route("/actions/runs/", strconv.FormatInt(run, 10), "/cancel"), nil)
}

// Merge squashes, so that one pull request is one commit and one deployment.
func (f forge) Merge(ctx context.Context, number int) error {
	return f.change(ctx, http.MethodPut, f.route("/pulls/", strconv.Itoa(number), "/merge"),
		map[string]string{"merge_method": "squash"})
}

func (f forge) route(parts ...string) string {
	route := "/repos/" + f.Repository
	for _, part := range parts {
		route += part
	}
	return route
}

// change passes on GitHub's own words when it understood the request and said no.
func (f forge) change(ctx context.Context, method, route string, fields map[string]string) error {
	body, err := json.Marshal(fields)
	if err != nil {
		return err
	}
	request, err := http.NewRequestWithContext(ctx, method, f.Origin+route, bytes.NewReader(body))
	if err != nil {
		return err
	}
	request.Header = f.headers()
	result, err := f.Transport.RoundTrip(request)
	if err != nil {
		return err
	}
	defer func() {
		if err := result.Body.Close(); err != nil {
			slog.ErrorContext(ctx, "failed to close connection")
		}
	}()
	switch result.StatusCode {
	case http.StatusOK, http.StatusAccepted, http.StatusNoContent:
		return nil
	case http.StatusForbidden, http.StatusNotFound, http.StatusMethodNotAllowed, http.StatusConflict,
		http.StatusUnprocessableEntity:
		var answer struct{ Message string }
		if json.NewDecoder(io.LimitReader(result.Body, 1<<20)).Decode(&answer) == nil && answer.Message != "" {
			return deployments.Refusal{Reason: "GitHub refused: " + answer.Message}
		}
	}
	return errors.New("GitHub did not accept the change")
}
