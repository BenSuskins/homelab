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

func (provider client) pulls(response http.ResponseWriter, request *http.Request) {
	owner, name, _ := strings.Cut(provider.Repository, "/")
	body, err := json.Marshal(
		map[string]any{"query": openPulls, "variables": map[string]string{"owner": owner, "name": name}},
	)
	if err != nil {
		response.WriteHeader(500)
		return
	}
	var result struct {
		Errors []json.RawMessage
		Data   struct {
			Repository struct{ PullRequests struct{ Nodes []pull } }
		}
	}
	err = provider.fetch(request.Context(), "POST", "/graphql", bytes.NewReader(body), &result)
	nodes := result.Data.Repository.PullRequests.Nodes
	if err != nil || len(result.Errors) != 0 || nodes == nil {
		response.WriteHeader(502)
		return
	}
	summaries := make([]map[string]any, 0, len(nodes))
	for _, node := range nodes {
		author := node.Author.Login
		if author == "" {
			author = "ghost"
		}
		readiness := strings.ToLower(node.Mergeable)
		if readiness != "mergeable" && readiness != "conflicting" {
			readiness = "unknown"
		}
		summaries = append(summaries, map[string]any{
			"number": node.Number, "title": node.Title, "authorLogin": author, "isDraft": node.Draft,
			"readiness": readiness, "createdAt": node.CreatedAt, "url": node.URL,
		})
	}
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(summaries); err != nil {
		slog.Error("Failed to write JSON response")
	}
}

type run struct {
	ID                 int64
	Name               string
	Title              string `json:"display_title"`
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

func (workflow run) finished() *time.Time {
	switch workflow.status() {
	case "succeeded", "failed", "cancelled":
		return workflow.Updated
	default:
		return nil
	}
}

func (provider client) recentRuns(ctx context.Context, workflow string, limit int) ([]run, error) {
	query := url.Values{"branch": {provider.Branch}, "per_page": {strconv.Itoa(limit)}}
	route := "/repos/" + provider.Repository + "/actions/workflows/" + workflow + "/runs?" + query.Encode()
	var result struct {
		Runs []run `json:"workflow_runs"`
	}
	if err := provider.fetch(ctx, "GET", route, nil, &result); err != nil {
		return nil, err
	}
	if result.Runs == nil {
		return nil, errors.New("GitHub returned no run list")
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
	runs, err := provider.recentRuns(request.Context(), workflow, limit)
	if err != nil {
		response.WriteHeader(502)
		return
	}
	summaries := make([]map[string]any, 0, len(runs))
	for _, entry := range runs {
		status := entry.status()
		finished := entry.finished()
		summaries = append(summaries, map[string]any{
			"identifier": entry.ID, "status": status, "url": entry.URL, "startedAt": entry.Started, "finishedAt": finished,
		})
	}
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(summaries); err != nil {
		slog.Error("Failed to write JSON response")
	}
}
