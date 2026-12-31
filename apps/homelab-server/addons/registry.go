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
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/deployments"
	deploymentsapi "github.com/BenSuskins/homelab/apps/homelab-server/internal/deployments/httpapi"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/health"
	healthapi "github.com/BenSuskins/homelab/apps/homelab-server/internal/health/httpapi"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/logs"
	logsapi "github.com/BenSuskins/homelab/apps/homelab-server/internal/logs/httpapi"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	mediaapi "github.com/BenSuskins/homelab/apps/homelab-server/internal/media/httpapi"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// Builtins is the production composition root. Order determines default placement.
func Builtins() []addon.Definition {
	products := new(media.Products)
	area := mediaapi.Area(products)
	monitors := new(health.Products)
	sources := new(logs.Products)
	desk := new(deployments.Desk)
	return []addon.Definition{
		github.Definition(deploymentsapi.Area(desk), desk),
		prometheus.Definition(healthapi.Area(monitors), monitors),
		loki.Definition(logsapi.Area(sources), sources),
		qbittorrent.Definition(area, products),
		plex.Definition(area, products),
		seerr.Definition(area, products),
		sonarr.Definition(area, products),
		radarr.Definition(area, products),
	}
}
