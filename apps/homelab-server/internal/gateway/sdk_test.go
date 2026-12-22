package gateway

import (
	"context"
	"strings"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/session"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/sessionfile"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func TestCustomTab(test *testing.T) {
	test.Setenv("AUTHELIA_CLIENT_SECRET", "test-secret")
	def := customTabDefinition(test)
	registry := func() []addon.Definition { return []addon.Definition{def} }
	const config = `version: 1
server: {name: Lab, url: https://lab.example.org}
auth:
  issuer: https://auth.example.org
  client_id: homelab
  groups: {user: household, admin: operators}
addons:
  network: {enabled: true, url: http://network}
layout:
  tabs:
    networking:
      - view: network.devices
        options: {limit: 1, zone: home}
`
	settings, err := Load([]byte(config), registry)
	if err != nil {
		test.Fatal(err)
	}
	if settings.Layout.Tabs["networking"][0].Options["zone"] != "HOME" {
		test.Fatal("custom option was not normalized")
	}
	if _, err := Load([]byte(strings.Replace(config, "zone: home", "zone: invalid", 1)), registry); err == nil {
		test.Fatal("accepted invalid addon option")
	}
	def.Views[0].Tab = "broken"
	delete(def.Views[0].Options, "zone")
	if settings.Addons[0].definition.Views[0].Tab != "networking" {
		test.Fatal("definition mutated after loading")
	}
	gateway := server{config: settings}
	gateway.sessions = session.New(new(sessionfile.Store), nil, gateway.config.Groups, nil)
	key, _, err := gateway.sessions.Start(session.Identity{Groups: []string{"household"}}, "")
	if err != nil {
		test.Fatal(err)
	}
	response := request(gateway.routes(), "GET", "/v1/views/network.devices", key, "")
	if response.Body.String() != `[{"label":"Router","detail":"Online","symbol":"","tone":""}]`+"\n" {
		test.Fatal(response.Code, response.Body.String())
	}
}

func customTabDefinition(test *testing.T) addon.Definition {
	return addon.Definition{
		ID: "network",
		Views: []addon.View{
			{
				Name: "devices",
				Tab:  "networking",
				Options: addon.Options{"limit": addon.Limit, "zone": func(raw any) (any, bool) {
					value, ok := raw.(string)
					return strings.ToUpper(value), ok && value == "home"
				}},
				Components: func(ctx context.Context, connection addon.Connection, options map[string]any) ([]addon.Component, error) {
					if connection.Origin != "http://network" || connection.Transport == nil ||
						options["zone"] != "HOME" {
						test.Fatal("missing connection or normalized options")
					}
					return []addon.Component{{Label: "Router", Detail: "Online"}, {Label: "Switch"}}, nil
				},
			},
		},
	}
}
