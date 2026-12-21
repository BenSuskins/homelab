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

// Builtins is the production composition root. Order determines default placement.
func Builtins() (addon.Registry, error) {
	return addon.NewRegistry(
		github.Definition(),
		prometheus.Definition(),
		loki.Definition(),
		qbittorrent.Definition(),
		plex.Definition(),
		seerr.Definition(),
	)
}
