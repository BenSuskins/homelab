// Package addon describes the trusted, compiled-in integrations available to an installation.
package addon

import (
	"bytes"
	"context"
	"fmt"
	"maps"
	"net/http"
	"slices"

	"go.yaml.in/yaml/v4"
)

// Component renders a label with a detail value, or a status badge when detail is absent.
type Component struct {
	Label  string `json:"label"`
	Detail string `json:"detail,omitempty"`
	Symbol string `json:"symbol"`
	Tone   string `json:"tone"`
}

// View identifies a native presentation. A view may also supply a widget.
type View struct {
	Name, Tab string
	// Area replaces the addon ID in the view's identifier, for views that describe a
	// subject, such as media, rather than the product behind it.
	Area       string
	Components func(ctx context.Context, connection Connection, options map[string]any) ([]Component, error)
	Widget     bool
	Options    Options
}

// Identifier names the view in layouts and in the manifest.
func (view View) Identifier(addon string) string {
	if view.Area != "" {
		addon = view.Area
	}
	return addon + "." + view.Name
}

type Connection struct {
	Origin    string
	Secret    string
	Transport http.RoundTripper
}

type Audience uint8

const (
	Members Audience = iota + 1
	Administrators
	MembersAndWidgets
)

type administratorKey struct{}

// WithAdministrator marks a request that comes from an administrator.
func WithAdministrator(ctx context.Context) context.Context {
	return context.WithValue(ctx, administratorKey{}, true)
}

// IsAdministrator lets a page leave out what this person can't use. Audience still guards the route.
func IsAdministrator(ctx context.Context) bool {
	administrator, _ := ctx.Value(administratorKey{}).(bool)
	return administrator
}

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

// Area is a subject that several addons serve together. Its routes are mounted once if
// any of them is enabled. The addons supply the products behind it.
type Area struct {
	ID string
	// Views are optional. They belong to the subject, so their identifiers start with its ID.
	Views      []View
	Operations []Operation
}

type Definition struct {
	ID string
	// Areas are optional. An addon without views needs one.
	Areas []*Area
	Views []View
	// Events is optional. It adds rows to the Home feed.
	Events    *Events
	SecretEnv string
	Configure func(yaml.Node) (Integration, error)
}

// A registry builds an ordered set of definitions for one installation.
type Registry func() []Definition

func (registry Registry) Definitions() ([]Definition, error) {
	definitions := slices.Clone(registry())
	seen := map[string]bool{}
	for index, definition := range definitions {
		if seen[definition.ID] || definition.ID == "" ||
			len(definition.Views) == 0 && len(definition.Areas) == 0 {
			return nil, fmt.Errorf("invalid or duplicate addon %q", definition.ID)
		}
		seen[definition.ID] = true
		if definition.Configure == nil {
			definition.Configure = Service(nil)
		}
		if err := validateViews(definition); err != nil {
			return nil, err
		}
		if definition.Events != nil {
			if err := definition.Events.validate(); err != nil {
				return nil, fmt.Errorf("%s: %w", definition.ID, err)
			}
		}
		definition.Views = cloneViews(definition.Views)
		definitions[index] = definition
	}
	return definitions, nil
}

func cloneViews(views []View) []View {
	result := slices.Clone(views)
	for index := range result {
		result[index].Options = maps.Clone(result[index].Options)
	}
	return result
}

func validateViews(definition Definition) error {
	seen := map[string]bool{}
	for _, view := range definition.Views {
		identifier := view.Identifier(definition.ID)
		if view.Name == "" || seen[identifier] || view.Tab == "" && !view.Widget {
			return fmt.Errorf("invalid view on %q", definition.ID)
		}
		if !slices.Contains([]string{"", "home", "deployments", "health", "media"}, view.Tab) &&
			view.Components == nil {
			return fmt.Errorf("custom tab %q requires components", view.Tab)
		}
		seen[identifier] = true
	}
	return nil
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
