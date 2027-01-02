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
	"net/url"
	"strconv"
	"strings"
	"time"
)

const openPulls = `query($owner:String!,$name:String!){
 repository(owner:$owner,name:$name){
 pullRequests(states:OPEN,first:50,orderBy:{field:CREATED_AT,direction:DESC}){
 nodes{number title author{login} isDraft mergeable createdAt url}
 }
 }
}`

func (provider client) fetch(ctx context.Context, method, route string, body io.Reader, target any) error {
	request, err := http.NewRequestWithContext(ctx, method, provider.Origin+route, body)
	if err != nil {
		return err
	}
	request.Header = provider.headers()
	result, err := provider.Transport.RoundTrip(request)
	if err != nil {
		return err
	}
	defer func() {
		if err := result.Body.Close(); err != nil {
			slog.ErrorContext(ctx, "failed to close connection")
		}
	}()
	if result.StatusCode != 200 {
		return fmt.Errorf("GitHub returned HTTP %d", result.StatusCode)
	}
	return json.NewDecoder(io.LimitReader(result.Body, 8<<20)).Decode(target)
}

type pull struct {
	Number    int                    `json:"number"`
	Title     string                 `json:"title"`
	Author    struct{ Login string } `json:"author"`
	Draft     bool                   `json:"isDraft"`
	Mergeable string                 `json:"mergeable"`
	CreatedAt string                 `json:"createdAt"`
	URL       string                 `json:"url"`
}

func (p pull) author() string {
	if p.Author.Login == "" {
		return "ghost"
	}
	return p.Author.Login
}

func (p pull) readiness() string {
	readiness := strings.ToLower(p.Mergeable)
	if readiness != "mergeable" && readiness != "conflicting" {
		return "unknown"
	}
	return readiness
}

func (provider client) open(ctx context.Context) ([]pull, error) {
	owner, name, _ := strings.Cut(provider.Repository, "/")
	body, err := json.Marshal(
		map[string]any{"query": openPulls, "variables": map[string]string{"owner": owner, "name": name}},
	)
	if err != nil {
		return nil, err
	}
	var result struct {
		Errors []json.RawMessage
		Data   struct {
			Repository struct{ PullRequests struct{ Nodes []pull } }
		}
	}
	if err := provider.fetch(ctx, "POST", "/graphql", bytes.NewReader(body), &result); err != nil {
		return nil, err
	}
	nodes := result.Data.Repository.PullRequests.Nodes
	if len(result.Errors) != 0 || nodes == nil {
		return nil, errors.New("GitHub sent no pull requests")
	}
	return nodes, nil
}

type run struct {
	ID                 int64
	Status, Conclusion string
	URL                string     `json:"html_url"`
	Started            *time.Time `json:"run_started_at"`
	Updated            *time.Time `json:"updated_at"`
}

func (workflow run) status() string {
	switch workflow.Status {
	case "waiting", "pending", "action_required":
		return "awaitingApproval"
	case "in_progress":
		return "running"
	case "completed":
		switch workflow.Conclusion {
		case "success", "skipped", "neutral":
			return "succeeded"
		case "cancelled":
			return "cancelled"
		case "action_required":
			return "awaitingApproval"
		default:
			return "failed"
		}
	default:
		return "queued"
	}
}

func (provider client) recent(ctx context.Context, workflow string, limit int) ([]run, error) {
	query := url.Values{"branch": {provider.Branch}, "per_page": {strconv.Itoa(limit)}}
	route := "/repos/" + provider.Repository + "/actions/workflows/" + workflow + "/runs?" + query.Encode()
	var result struct {
		Runs []run `json:"workflow_runs"`
	}
	if err := provider.fetch(ctx, "GET", route, nil, &result); err != nil {
		return nil, err
	}
	if result.Runs == nil {
		return nil, errors.New("GitHub sent no runs")
	}
	return result.Runs, nil
}
