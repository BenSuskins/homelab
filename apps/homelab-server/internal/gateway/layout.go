package gateway

import (
	"fmt"
	"maps"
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

func (placement *Placement) UnmarshalYAML(node *yaml.Node) error {
	if node.Kind == yaml.ScalarNode {
		return node.Decode(&placement.View)
	}
	type plain Placement
	for index := 0; index < len(node.Content); index += 2 {
		if key := node.Content[index].Value; key != "view" && key != "options" {
			return fmt.Errorf("invalid placement field")
		}
	}
	return node.Decode((*plain)(placement))
}

type Layout struct {
	Navigation []Tab                  `json:"navigation"`
	Tabs       map[string][]Placement `json:"tabs"`
	Widgets    []Placement            `json:"widgets"`
}

func resolveLayout(instances []Instance, tabs map[string][]Placement, widgets []Placement) (Layout, error) {
	layout := Layout{Tabs: tabs, Widgets: widgets}
	if tabs == nil {
		layout.Tabs = map[string][]Placement{}
	}
	if widgets == nil {
		layout.Widgets = []Placement{}
	}
	views := map[string]addon.View{}
	for _, instance := range instances {
		for _, view := range instance.definition.Views {
			id := instance.ID + "." + view.Name
			views[id] = view
			if tabs == nil && view.Tab != "" {
				layout.Tabs[view.Tab] = append(layout.Tabs[view.Tab], Placement{View: id})
			}
			if widgets == nil && view.Widget {
				layout.Widgets = append(layout.Widgets, Placement{View: id})
			}
		}
	}
	for tab, items := range layout.Tabs {
		if tab == "" || len(items) == 0 {
			return layout, fmt.Errorf("empty tab")
		}
		if err := validate(views, tab, items); err != nil {
			return layout, err
		}
	}
	layout.Navigation = navigation(layout.Tabs)
	return layout, validate(views, "", layout.Widgets)
}

type Tab struct {
	ID     string `json:"id"`
	Title  string `json:"title"`
	Symbol string `json:"symbol"`
}

func navigation(tabs map[string][]Placement) []Tab {
	// Home also provides access to account settings on minimal installations.
	result := []Tab{{"home", "Home", "square.grid.2x2"}}
	custom := maps.Clone(tabs)
	delete(custom, "home")
	for _, tab := range []Tab{
		{"deployments", "Deployments", "arrow.triangle.2.circlepath"},
		{"health", "Health", "waveform.path.ecg"},
		{"media", "Media", "play.rectangle.on.rectangle"},
	} {
		if _, enabled := tabs[tab.ID]; enabled {
			result = append(result, tab)
		}
		delete(custom, tab.ID)
	}
	for _, id := range slices.Sorted(maps.Keys(custom)) {
		title := strings.ToUpper(id[:1]) + id[1:]
		result = append(result, Tab{id, title, "square.grid.2x2"})
	}
	return result
}

func validate(views map[string]addon.View, tab string, items []Placement) error {
	seen := map[string]bool{}
	for _, placement := range items {
		view, ok := views[placement.View]
		if !ok || seen[placement.View] || (tab == "" && !view.Widget) || (tab != "" && tab != view.Tab) {
			return fmt.Errorf("unsupported, disabled or duplicate placement %q in %q", placement.View, tab)
		}
		seen[placement.View] = true
		if err := validateOptions(view, placement, tab == ""); err != nil {
			return err
		}
	}
	return nil
}

func validateOptions(view addon.View, placement Placement, widget bool) error {
	for name, val := range placement.Options {
		valid := false
		switch name {
		case "limit":
			limit, ok := val.(int)
			valid = ok && limit > 0 && limit <= 100
		case "show_duration", "hide_when_empty":
			_, valid = val.(bool)
		case "refresh_interval":
			raw, _ := val.(string)
			duration, err := time.ParseDuration(raw)
			valid = err == nil && duration >= 10*time.Second && duration <= time.Hour
			placement.Options[name] = int(duration.Seconds())
		}
		if !valid || widget || !slices.Contains(strings.Fields(view.Options), name) {
			return fmt.Errorf("invalid option %s on %s", name, placement.View)
		}
	}
	return nil
}

func (layout Layout) placements() map[string]Placement {
	result := make(map[string]Placement)
	for _, items := range layout.Tabs {
		for _, placement := range items {
			result[placement.View] = placement
		}
	}
	return result
}
