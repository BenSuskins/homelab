package addons

import (
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/github"
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/loki"
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/plex"
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/prometheus"
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/qbittorrent"
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/seerr"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func Registry() addon.Registry {
	var registry addon.Registry
	for _, definition := range []addon.Definition{
		github.Definition(), prometheus.Definition(), loki.Definition(),
		qbittorrent.Definition(), plex.Definition(), seerr.Definition(),
	} {
		if err := registry.Register(definition); err != nil {
			panic(err)
		}
	}
	return registry
}
