package github

import (
	"encoding/json"
	"errors"
	"net/http"
	"path"
	"regexp"
	"slices"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/deployments"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"go.yaml.in/yaml/v4"
)

// Definition offers the summaries that Home and the widgets still draw themselves,
// and puts GitHub behind the deployments port.
func Definition(area *addon.Area, desk *deployments.Desk) addon.Definition {
	return addon.Definition{
		ID:   "github",
		Area: area,
		Views: []addon.View{
			{
				Name:    "activity",
				Tab:     "home",
				Options: addon.Options{"limit": addon.Limit, "show_duration": addon.Boolean},
			},
			{Name: "workflows", Tab: "deployments", Options: addon.Options{"limit": addon.Limit}},
			{Name: "run_history", Tab: "deployments", Options: addon.Options{"limit": addon.Limit}},
			{Name: "status", Widget: true},
			{
				Name:    "pull_requests",
				Tab:     "deployments",
				Widget:  true,
				Options: addon.Options{"limit": addon.Limit},
			},
		},
		Events:    deploymentEvents(),
		SecretEnv: "GITHUB_TOKEN",
		Configure: func(node yaml.Node) (addon.Integration, error) {
			integration, err := configure(node)
			if operations := integration.Operations; operations != nil {
				config, _ := integration.Public.(settings)
				integration.Operations = func(connection addon.Connection) []addon.Operation {
					desk.UseForge(forge{client{config, connection}})
					return operations(connection)
				}
			}
			return integration, err
		},
	}
}

type settings struct {
	Enabled    bool     `json:"-"`
	Repository string   `json:"repository"`
	Branch     string   `json:"branch"`
	Workflows  []string `json:"workflows"`
}

func configure(node yaml.Node) (addon.Integration, error) {
	var config settings
	if err := addon.Decode(node, &config); err != nil {
		return addon.Integration{}, err
	}
	if !config.Enabled {
		return addon.Integration{}, nil
	}
	if config.Branch == "" {
		config.Branch = "main"
	}
	owner, repo, found := strings.Cut(config.Repository, "/")
	if !found || !validPathComponent(owner) || !validPathComponent(repo) || len(config.Workflows) == 0 ||
		strings.ContainsAny(config.Branch, " ?#&\n") {
		return addon.Integration{}, errors.New("invalid repository, branch or workflows")
	}
	for index, name := range config.Workflows {
		if !validPathComponent(name) || (path.Ext(name) != ".yml" && path.Ext(name) != ".yaml") ||
			slices.Contains(config.Workflows[:index], name) {
			return addon.Integration{}, errors.New("invalid or duplicate workflow file")
		}
	}
	return addon.Integration{
		Enabled:    true,
		Origin:     "https://api.github.com",
		Public:     config,
		Operations: config.operations,
	}, nil
}

// Repository names and workflow filenames must fit in one URL path segment.
// Dispatch authorization separately requires a configured workflow and admin access.
var pathComponent = regexp.MustCompile(`^[A-Za-z0-9_.-]+$`)

func validPathComponent(value string) bool {
	return value != "." && value != ".." && pathComponent.MatchString(value)
}

type client struct {
	settings
	addon.Connection
}

func (config settings) operations(connection addon.Connection) []addon.Operation {
	provider := client{config, connection}
	return []addon.Operation{
		{
			Pattern:  "GET /v1/addons/github/runs/{workflow}",
			Audience: addon.MembersAndWidgets,
			Handle:   provider.runs,
		},
		{Pattern: "GET /v1/addons/github/pulls", Audience: addon.MembersAndWidgets, Handle: provider.pulls},
		{
			Pattern:  "GET /v1/addons/github/pulls/{number}",
			Audience: addon.Members,
			Handle:   provider.action("/pulls/{number}", ""),
		},
		{
			Pattern:  "POST /v1/addons/github/dispatch/{workflow}",
			Audience: addon.Administrators,
			Handle:   provider.dispatch,
		},
		{
			Pattern:  "POST /v1/addons/github/cancel/{id}",
			Audience: addon.Administrators,
			Handle:   provider.action("/actions/runs/{id}/cancel", "{}"),
		},
		{
			Pattern:  "PUT /v1/addons/github/merge/{number}",
			Audience: addon.Administrators,
			Handle:   provider.action("/pulls/{number}/merge", `{"merge_method":"squash"}`),
		},
		{Pattern: "GET /v1/images/u/{id}", Audience: addon.Members, Handle: provider.avatar},
	}
}

func (provider client) avatar(response http.ResponseWriter, request *http.Request) {
	image := upstream.Request{
		Origin: "https://avatars.githubusercontent.com",
		Path:   upstream.NumericPath(request, "/u/{id}"),
	}
	image.Send(response, request, provider.Transport)
}

func (provider client) headers() http.Header {
	headers := make(http.Header)
	headers.Set("Authorization", "Bearer "+provider.Secret)
	headers.Set("Content-Type", "application/json")
	return headers
}

func (provider client) action(template, body string) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		outbound := upstream.Request{
			Origin: provider.Origin, Path: upstream.NumericPath(request, "/repos/"+provider.Repository+template),
			Headers: provider.headers(), Body: body,
			Response: func(result *http.Response, _ http.Header) {
				if result.StatusCode == http.StatusUnauthorized {
					result.StatusCode = http.StatusForbidden
				}
			},
		}
		outbound.Send(response, request, provider.Transport)
	}
}

func (provider client) dispatch(response http.ResponseWriter, request *http.Request) {
	workflow := request.PathValue("workflow")
	if !slices.Contains(provider.Workflows, workflow) {
		response.WriteHeader(400)
		return
	}
	var input struct {
		Ref    string            `json:"ref"`
		Inputs map[string]string `json:"inputs,omitempty"`
	}
	if request.ContentLength != 0 {
		if err := json.NewDecoder(request.Body).Decode(&input); err != nil ||
			input.Ref != "" && input.Ref != provider.Branch {
			response.WriteHeader(400)
			return
		}
	}
	input.Ref = provider.Branch
	payload, err := json.Marshal(input)
	if err != nil {
		response.WriteHeader(400)
		return
	}
	provider.action("/actions/workflows/"+workflow+"/dispatches", string(payload))(response, request)
}
