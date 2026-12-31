package httpapi

import (
	"net/http"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

// Area holds every media route. The server mounts it once if any media addon is enabled.
func Area(products *media.Products) *addon.Area {
	routes := append(downloadRoutes(products), activityRoute(products))
	routes = append(routes, libraryRoutes(products)...)
	routes = append(routes, signInRoutes(products)...)
	routes = append(routes, searchRoutes(products)...)
	return &addon.Area{ID: "media", Operations: append(routes, catalogueRoutes(products)...)}
}

func missing(response http.ResponseWriter, subject string) {
	write(response, http.StatusNotFound, screen.Failure{Message: "This server does not offer " + subject + "."})
}
