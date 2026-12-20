package gateway

import (
	"context"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/access"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func TestCustomTab(t *testing.T) {
	var registry addon.Registry
	def := addon.Definition{ID: "network", Views: []addon.View{{Name: "devices", Tab: "networking", Options: "limit", List: func(ctx context.Context, origin, token string) ([]addon.Item, error) {
		return []addon.Item{{Title: "Router", Detail: "Online"}, {Title: "Switch"}}, nil
	}}}}
	if err := registry.Register(def); err != nil {
		t.Fatal(err)
	}
	def.Views[0].Tab = "broken"
	registered, _ := registry.Lookup("network")
	instances := []Instance{{ID: "network", definition: registered}}
	layout, err := resolveLayout(instances, map[string][]Placement{"networking": {{View: "network.devices", Options: map[string]any{"limit": 1}}}}, nil)
	if err != nil {
		t.Fatal(err)
	}
	s := server{config: Config{Addons: instances, Layout: layout}}
	key := s.sessions.issue(grant{role: access.User, expires: time.Now().Add(time.Minute)})
	w := request(s.routes(), "GET", "/v1/views/network.devices", key, "")
	if w.Body.String() != `[{"title":"Router","detail":"Online"}]`+"\n" {
		t.Fatal(w.Code, w.Body.String())
	}
}
