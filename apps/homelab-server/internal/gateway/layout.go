package gateway

import (
	"fmt"
	"maps"
	"slices"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"go.yaml.in/yaml/v4"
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

func resolveLayout(config Config, tabs map[string][]Placement, widgets []Placement) (Layout, error) {
	layout := Layout{Tabs: tabs, Widgets: widgets}
	if tabs == nil {
		layout.Tabs = map[string][]Placement{}
	}
	if widgets == nil {
		layout.Widgets = []Placement{}
	}
	views := map[string]addon.View{}
	for _, instance := range config.Addons {
		for _, view := range instance.definition.Views {
			identifier := view.Identifier(instance.ID)
			if _, taken := views[identifier]; taken {
				return layout, fmt.Errorf("more than one enabled addon provides %q", identifier)
			}
			views[identifier] = view
			layout.placeByDefault(identifier, view, tabs == nil, widgets == nil)
		}
	}
	for _, area := range config.areas() {
		for _, view := range area.Views {
			views[view.Identifier(area.ID)] = view
			layout.placeByDefault(view.Identifier(area.ID), view, tabs == nil, widgets == nil)
		}
	}
	if config.DataDir != "" {
		// The feed mixes events from every addon, so the server owns its view.
		views[eventsView] = addon.View{Tab: "home"}
		layout.placeByDefault(eventsView, views[eventsView], tabs == nil, false)
	}
	if err := validateTabs(views, layout.Tabs); err != nil {
		return layout, err
	}
	layout.Navigation = navigation(layout.Tabs)
	return layout, validate(views, "", layout.Widgets)
}

func (layout *Layout) placeByDefault(identifier string, view addon.View, onTab, asWidget bool) {
	if onTab && view.Tab != "" {
		layout.Tabs[view.Tab] = append(layout.Tabs[view.Tab], Placement{View: identifier})
	}
	if asWidget && view.Widget {
		layout.Widgets = append(layout.Widgets, Placement{View: identifier})
	}
}

func validateTabs(views map[string]addon.View, tabs map[string][]Placement) error {
	for tab, items := range tabs {
		if tab == "" || len(items) == 0 {
			return fmt.Errorf("empty tab")
		}
		if err := validate(views, tab, items); err != nil {
			return err
		}
	}
	return nil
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
		{"deployments", "Deployments", "shippingbox"},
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
	for index, placement := range items {
		view, ok := views[placement.View]
		if !ok || seen[placement.View] || (tab == "" && !view.Widget) || (tab != "" && tab != view.Tab) {
			return fmt.Errorf("unsupported, disabled or duplicate placement %q in %q", placement.View, tab)
		}
		seen[placement.View] = true
		if tab == "" && len(placement.Options) > 0 {
			return fmt.Errorf("widgets do not support options")
		}
		options, err := view.Options.Parse(placement.Options)
		if err != nil {
			return fmt.Errorf("%s: %w", placement.View, err)
		}
		items[index].Options = options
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
