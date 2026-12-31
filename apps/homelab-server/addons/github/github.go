package github

import (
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

// Definition puts GitHub behind the deployments port.
func Definition(desk *deployments.Desk, areas ...*addon.Area) addon.Definition {
	return addon.Definition{
		ID:    "github",
		Areas: areas,
		Views: []addon.View{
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
	return []addon.Operation{
		{Pattern: "GET /v1/images/u/{id}", Audience: addon.Members, Handle: client{config, connection}.avatar},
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
