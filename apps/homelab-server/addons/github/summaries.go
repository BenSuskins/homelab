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
	"slices"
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
			slog.Error("Failed to close connection")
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

func (provider client) pulls(response http.ResponseWriter, request *http.Request) {
	nodes, err := provider.open(request.Context())
	if err != nil {
		response.WriteHeader(502)
		return
	}
	summaries := make([]map[string]any, 0, len(nodes))
	for _, node := range nodes {
		summaries = append(summaries, map[string]any{
			"number": node.Number, "title": node.Title, "authorLogin": node.author(), "isDraft": node.Draft,
			"readiness": node.readiness(), "createdAt": node.CreatedAt, "url": node.URL,
		})
	}
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(summaries); err != nil {
		slog.Error("Failed to write JSON response")
	}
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

func (provider client) runs(response http.ResponseWriter, request *http.Request) {
	workflow := request.PathValue("workflow")
	limit, err := strconv.Atoi(request.URL.Query().Get("limit"))
	if !slices.Contains(provider.Workflows, workflow) || err != nil || limit < 1 || limit > 100 {
		response.WriteHeader(400)
		return
	}
	found, err := provider.recent(request.Context(), workflow, limit)
	if err != nil {
		response.WriteHeader(502)
		return
	}
	summaries := make([]map[string]any, 0, len(found))
	for _, entry := range found {
		status := entry.status()
		var finished *time.Time
		if status == "succeeded" || status == "failed" || status == "cancelled" {
			finished = entry.Updated
		}
		summaries = append(summaries, map[string]any{
			"identifier": entry.ID, "status": status, "url": entry.URL, "startedAt": entry.Started, "finishedAt": finished,
		})
	}
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(summaries); err != nil {
		slog.Error("Failed to write JSON response")
	}
}
