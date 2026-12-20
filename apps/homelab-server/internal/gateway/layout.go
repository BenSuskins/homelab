package gateway

import (
	"fmt"
	"slices"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"go.yaml.in/yaml/v3"
)

type Placement struct {
	View    string         `json:"view"`
	Options map[string]any `json:"options,omitempty"`
}

func (p *Placement) UnmarshalYAML(n *yaml.Node) error {
	if n.Kind == yaml.ScalarNode {
		return n.Decode(&p.View)
	}
	type plain Placement
	for i := 0; i < len(n.Content); i += 2 {
		if key := n.Content[i].Value; key != "view" && key != "options" {
			return fmt.Errorf("invalid placement field")
		}
	}
	return n.Decode((*plain)(p))
}

type Layout struct {
	Tabs    map[string][]Placement `json:"tabs"`
	Widgets []Placement            `json:"widgets"`
}

func resolveLayout(instances []Instance, tabs map[string][]Placement, widgets []Placement) (Layout, error) {
	l := Layout{Tabs: tabs, Widgets: widgets}
	if tabs == nil {
		l.Tabs = map[string][]Placement{}
	}
	if widgets == nil {
		l.Widgets = []Placement{}
	}
	views := map[string]addon.View{}
	// Built-in defaults match the order of the native screens.
	order := []string{"github", "prometheus", "loki", "qbittorrent", "plex", "seerr"}
	instances = slices.Clone(instances)
	slices.SortStableFunc(instances, func(a, b Instance) int { return slices.Index(order, a.ID) - slices.Index(order, b.ID) })
	for _, a := range instances {
		for _, v := range a.definition.Views {
			id := a.ID + "." + v.Name
			views[id] = v
			if tabs == nil && v.Tab != "" {
				l.Tabs[v.Tab] = append(l.Tabs[v.Tab], Placement{View: id})
			}
			if widgets == nil && v.Widget {
				l.Widgets = append(l.Widgets, Placement{View: id})
			}
		}
	}
	validate := func(tab string, items []Placement) error {
		seen := map[string]bool{}
		for _, p := range items {
			v, ok := views[p.View]
			if !ok || seen[p.View] || (tab == "" && !v.Widget) || (tab != "" && tab != v.Tab) {
				return fmt.Errorf("unsupported, disabled or duplicate placement %q in %q", p.View, tab)
			}
			seen[p.View] = true
			for name, val := range p.Options {
				valid := false
				switch name {
				case "limit":
					n, ok := val.(int)
					valid = ok && n > 0 && n <= 100
				case "show_duration", "hide_when_empty":
					_, valid = val.(bool)
				case "refresh_interval":
					raw, _ := val.(string)
					d, e := time.ParseDuration(raw)
					valid = e == nil && d >= 10*time.Second && d <= time.Hour
					p.Options[name] = int(d.Seconds())
				}
				if !valid || tab == "" || !slices.Contains(strings.Fields(v.Options), name) {
					return fmt.Errorf("invalid option %s on %s", name, p.View)
				}
			}
		}
		return nil
	}
	for tab, items := range l.Tabs {
		if tab == "" || len(items) == 0 {
			return l, fmt.Errorf("empty tab")
		}
		if err := validate(tab, items); err != nil {
			return l, err
		}
	}
	return l, validate("", l.Widgets)
}
