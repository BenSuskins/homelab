// Package addon describes the trusted, compiled-in integrations available to an installation.
package addon

import (
	"bytes"
	"context"
	"fmt"
	"maps"
	"net/http"
	"slices"

	"go.yaml.in/yaml/v3"
)

// List returns data for a native list on an addon-defined tab. Implementations
// receive the configured origin and resolved secret only on the server.
type Item struct {
	Title  string `json:"title"`
	Detail string `json:"detail"`
}

type List func(ctx context.Context, origin, token string) ([]Item, error)

// View identifies a native presentation. A view may also supply a widget.
type View struct {
	Name, Tab string
	List      List
	Widget    bool
	Options   Options
}

type Connection struct {
	LookupOrigin func(string) string
	Origin       string
	Secret       string
	Transport    http.RoundTripper
}

type Audience uint8

const (
	Members Audience = iota + 1
	Administrators
	MembersAndWidgets
)

type Operation struct {
	Pattern  string
	Audience Audience
	Handle   http.HandlerFunc
}

type Integration struct {
	Enabled bool
	Origin  string
	// Public is the optional, non-secret metadata included in the manifest.
	Public     any
	Operations func(Connection) []Operation
}

type Definition struct {
	ID        string
	Views     []View
	SecretEnv string
	Configure func(yaml.Node) (Integration, error)
}

type Registry struct {
	entries map[string]Definition
	order   []string
}

func NewRegistry(definitions ...Definition) (Registry, error) {
	var registry Registry
	for _, definition := range definitions {
		if err := registry.Register(definition); err != nil {
			return Registry{}, err
		}
	}
	return registry, nil
}

func cloneViews(views []View) []View {
	result := slices.Clone(views)
	for index := range result {
		result[index].Options = maps.Clone(result[index].Options)
	}
	return result
}

func (registry Registry) Order() []string { return slices.Clone(registry.order) }

func (registry *Registry) Register(definition Definition) error {
	if registry.entries == nil {
		registry.entries = make(map[string]Definition)
	}
	if _, ok := registry.entries[definition.ID]; ok || definition.ID == "" || len(definition.Views) == 0 {
		return fmt.Errorf("invalid or duplicate addon %q", definition.ID)
	}
	if definition.Configure == nil {
		definition.Configure = Service(nil)
	}
	definition.Views = cloneViews(definition.Views)
	seen := map[string]bool{}
	for _, view := range definition.Views {
		if view.Name == "" || seen[view.Name] || view.Tab == "" && !view.Widget {
			return fmt.Errorf("invalid view on %q", definition.ID)
		}
		if !slices.Contains([]string{"", "home", "deployments", "health", "media"}, view.Tab) &&
			view.List == nil {
			return fmt.Errorf("custom tab %q requires a list provider", view.Tab)
		}
		seen[view.Name] = true
	}
	registry.entries[definition.ID] = definition
	registry.order = append(registry.order, definition.ID)
	return nil
}

func (registry Registry) Lookup(id string) (Definition, bool) {
	definition, ok := registry.entries[id]
	definition.Views = cloneViews(definition.Views)
	return definition, ok
}

// Decode keeps unknown keys an error even when settings are decoded by a plugin.
func Decode(node yaml.Node, settings any) error {
	data, err := yaml.Marshal(node)
	if err != nil {
		return err
	}
	decoder := yaml.NewDecoder(bytes.NewReader(data))
	decoder.KnownFields(true)
	if err := decoder.Decode(settings); err != nil {
		return fmt.Errorf("invalid addon settings")
	}
	return nil
}

func Service(operations func(Connection) []Operation) func(yaml.Node) (Integration, error) {
	return func(node yaml.Node) (Integration, error) {
		var config struct {
			Enabled bool
			URL     string
		}
		if err := Decode(node, &config); err != nil {
			return Integration{}, err
		}
		return Integration{Enabled: config.Enabled, Origin: config.URL, Operations: operations}, nil
	}
}
