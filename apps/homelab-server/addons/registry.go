package addons

import (
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/github"
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/loki"
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/plex"
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/prometheus"
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/qbittorrent"
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/radarr"
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/seerr"
	"github.com/BenSuskins/homelab/apps/homelab-server/addons/sonarr"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media/httpapi"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// Builtins is the production composition root. Order determines default placement.
func Builtins() []addon.Definition {
	products := new(media.Products)
	area := httpapi.Area(products)
	return []addon.Definition{
		github.Definition(),
		prometheus.Definition(),
		loki.Definition(),
		qbittorrent.Definition(area, products),
		plex.Definition(area, products),
		seerr.Definition(area, products),
		sonarr.Definition(area, products),
		radarr.Definition(area, products),
	}
}
