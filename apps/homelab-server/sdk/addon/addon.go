// Package addon describes the trusted, compiled-in integrations available to an installation.
package addon

import (
	"context"
	"fmt"
	"regexp"
	"slices"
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
	Options   string // Space-separated supported option names
}

type Definition struct {
	ID          string
	Views       []View
	SecretEnv   string
	Read, Write *regexp.Regexp // Match METHOD followed by a space and a canonical provider path.
}

func (d Definition) Operation(method, path string) (write, ok bool) {
	key := method + " " + path
	if d.Read != nil && d.Read.MatchString(key) {
		return false, true
	}
	if d.Write != nil && d.Write.MatchString(key) {
		return true, true
	}
	return false, false
}

type Registry struct{ entries map[string]Definition }

func (r *Registry) Register(d Definition) error {
	if r.entries == nil {
		r.entries = make(map[string]Definition)
	}
	if _, ok := r.entries[d.ID]; ok || d.ID == "" || len(d.Views) == 0 {
		return fmt.Errorf("invalid or duplicate addon %q", d.ID)
	}
	d.Views = slices.Clone(d.Views)
	seen := map[string]bool{}
	for _, view := range d.Views {
		if view.Name == "" || seen[view.Name] || view.Tab == "" && !view.Widget {
			return fmt.Errorf("invalid view on %q", d.ID)
		}
		if !slices.Contains([]string{"", "home", "deployments", "health", "media"}, view.Tab) && view.List == nil {
			return fmt.Errorf("custom tab %q requires a list provider", view.Tab)
		}
		seen[view.Name] = true
	}
	r.entries[d.ID] = d
	return nil
}
func (r Registry) Lookup(id string) (Definition, bool) {
	d, ok := r.entries[id]
	d.Views = slices.Clone(d.Views)
	return d, ok
}
