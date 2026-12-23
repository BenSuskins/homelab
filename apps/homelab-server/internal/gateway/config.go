package gateway

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/access"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"go.yaml.in/yaml/v3"
)

type Config struct {
	Name, Origin, Issuer, ClientID, Secret string
	Groups                                 access.Groups
	Addons                                 []Instance
	Layout                                 Layout
	// DataDir holds the event database. Without it the server has no Home feed.
	DataDir string
	// EventsToken is what services present to report events. Without it none are accepted.
	EventsToken string
}

type fileConfig struct {
	Version int
	Server  struct{ Name, URL string }
	Auth    struct {
		Issuer   string
		ClientID string `yaml:"client_id"`
		Groups   access.Groups
	}
	Addons map[string]yaml.Node
	Layout struct {
		Tabs    map[string][]Placement
		Widgets []Placement
	}
}

type Instance struct {
	ID          string
	URL, Token  string
	definition  addon.Definition
	integration addon.Integration
}

func (instance Instance) MarshalJSON() ([]byte, error) {
	return json.Marshal(struct {
		ID       string `json:"id"`
		Settings any    `json:"settings,omitempty"`
	}{instance.ID, instance.integration.Public})
}

func validOrigin(raw string, local bool) bool {
	origin, err := url.Parse(raw)
	if err != nil || origin.Hostname() == "" || origin.User != nil {
		return false
	}
	if origin.Path != "" || origin.RawQuery != "" || origin.Fragment != "" || origin.ForceQuery {
		return false
	}
	return origin.Scheme == "https" || local && origin.Scheme == "http"
}

func Load(data []byte, registry addon.Registry) (Config, error) {
	var file fileConfig
	var config Config
	decoder := yaml.NewDecoder(strings.NewReader(string(data)))
	decoder.KnownFields(true)
	if decoder.Decode(&file) != nil || !errors.Is(decoder.Decode(new(any)), io.EOF) || file.Version != 1 {
		return config, fmt.Errorf("expected a single version 1 config.yml with known keys")
	}
	config.Name = file.Server.Name
	config.Origin = file.Server.URL
	config.ClientID = file.Auth.ClientID
	config.Issuer = file.Auth.Issuer
	config.Groups = file.Auth.Groups
	config.Secret = strings.TrimSpace(os.Getenv("AUTHELIA_CLIENT_SECRET"))
	config.DataDir = strings.TrimSpace(os.Getenv("HOMELAB_DATA_DIR"))
	config.EventsToken = strings.TrimSpace(os.Getenv("HOMELAB_EVENTS_TOKEN"))
	if config.Secret == "" {
		return config, fmt.Errorf("missing AUTHELIA_CLIENT_SECRET")
	}
	if !validOrigin(config.Origin, false) || !validOrigin(config.Issuer, false) || config.ClientID == "" ||
		!config.Groups.Valid() {
		return config, fmt.Errorf(
			"configure HTTPS server.url and auth.issuer, client_id and valid access groups",
		)
	}
	instances, err := loadAddons(file.Addons, registry)
	if err != nil {
		return Config{}, err
	}
	config.Addons = instances
	layout, err := resolveLayout(config, file.Layout.Tabs, file.Layout.Widgets)
	if err != nil {
		return Config{}, err
	}
	placements := layout.placements()
	for index, instance := range config.Addons {
		config.Addons[index].integration.Operations = instance.withComponents(placements)
	}
	config.Layout = layout
	return config, nil
}

func loadAddons(settings map[string]yaml.Node, registry addon.Registry) ([]Instance, error) {
	var instances []Instance

	definitions, err := registry.Definitions()
	if err != nil {
		return nil, err
	}
	for _, definition := range definitions {
		identifier := definition.ID
		node, exists := settings[identifier]
		if !exists {
			continue
		}
		delete(settings, identifier)
		instance, enabled, err := configureAddon(definition, node)
		if err != nil {
			return nil, err
		}
		if !enabled {
			continue
		}
		instances = append(instances, instance)
	}
	for id := range settings {
		return nil, fmt.Errorf("unknown addon %q", id)
	}
	if len(instances) == 0 {
		return nil, fmt.Errorf("enable at least one addon")
	}
	return instances, nil
}

func configureAddon(definition addon.Definition, node yaml.Node) (Instance, bool, error) {
	integration, err := definition.Configure(node)
	if err != nil {
		return Instance{}, false, fmt.Errorf("%s: %w", definition.ID, err)
	}
	if !integration.Enabled {
		return Instance{}, false, nil
	}
	if !validOrigin(integration.Origin, true) {
		return Instance{}, false, fmt.Errorf("invalid %s origin", definition.ID)
	}
	instance := Instance{ID: definition.ID, URL: integration.Origin, definition: definition, integration: integration}
	if env := definition.SecretEnv; env != "" {
		instance.Token = strings.TrimSpace(os.Getenv(env))
		if instance.Token == "" {
			return Instance{}, false, fmt.Errorf("missing %s", env)
		}
	}
	return instance, true, nil
}
