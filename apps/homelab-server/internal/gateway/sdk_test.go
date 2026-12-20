package gateway

import (
	"context"
	"go.yaml.in/yaml/v3"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/access"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/session"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/sessionfile"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func TestCustomTab(test *testing.T) {
	var registry addon.Registry
	def := addon.Definition{
		ID: "network",
		Views: []addon.View{
			{
				Name:    "devices",
				Tab:     "networking",
				Options: "limit",
				List: func(ctx context.Context, origin, token string) ([]addon.Item, error) {
					return []addon.Item{{Title: "Router", Detail: "Online"}, {Title: "Switch"}}, nil
				},
			},
		},
	}
	if err := registry.Register(def); err != nil {
		test.Fatal(err)
	}
	def.Views[0].Tab = "broken"
	var settings map[string]yaml.Node
	if err := yaml.Unmarshal([]byte("network: {enabled: true, url: http://network}"), &settings); err != nil {
		test.Fatal(err)
	}
	instances, err := loadAddons(settings, registry)
	if err != nil {
		test.Fatal(err)
	}
	layout, err := resolveLayout(
		instances,
		map[string][]Placement{"networking": {{View: "network.devices", Options: map[string]any{"limit": 1}}}},
		nil,
	)
	if err != nil {
		test.Fatal(err)
	}
	gateway := server{
		config: Config{Groups: access.Groups{AllowAuthenticated: true}, Addons: instances, Layout: layout},
	}
	gateway.sessions = session.New(new(sessionfile.Store), nil, gateway.config.Groups, nil)
	key, _, _ := gateway.sessions.Start(session.Identity{}, "")
	response := request(gateway.routes(), "GET", "/v1/views/network.devices", key, "")
	if response.Body.String() != `[{"title":"Router","detail":"Online"}]`+"\n" {
		test.Fatal(response.Code, response.Body.String())
	}
}
