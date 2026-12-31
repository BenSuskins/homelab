// Package radarr adapts Radarr to the media search port, for films.
package radarr

import (
	"context"
	"net/url"
	"strconv"

	"github.com/BenSuskins/homelab/apps/homelab-server/addons/servarr"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func Definition(area *addon.Area, products *media.Products) addon.Definition {
	return servarr.Definition("radarr", "RADARR_API_KEY", area, func(connection addon.Connection) {
		products.UseSearcher(media.Movie, Searcher{servarr.Client{Product: "Radarr", Connection: connection}})
	})
}

type Searcher struct{ servarr.Client }

func (s Searcher) Find(ctx context.Context, title media.Title) (*media.Holding, error) {
	var movies []struct {
		ID                 int
		Monitored, HasFile bool
	}
	if err := s.Get(ctx, "movie", url.Values{"tmdbId": {strconv.Itoa(title.ID)}}, &movies); err != nil {
		return nil, err
	}
	if len(movies) == 0 {
		return nil, nil
	}
	return &media.Holding{Record: movies[0].ID, Monitored: movies[0].Monitored, Downloaded: movies[0].HasFile}, nil
}

func (s Searcher) Season(context.Context, int, int) (media.SeasonHolding, error) {
	return media.SeasonHolding{}, media.ErrInvalid
}

func (s Searcher) Search(ctx context.Context, target media.Target) (int, error) {
	if target.Season != nil || target.Episode != 0 {
		return 0, media.ErrInvalid
	}
	return s.Start(ctx, struct {
		Name     string `json:"name"`
		MovieIDs []int  `json:"movieIds"`
	}{"MoviesSearch", []int{target.Record}})
}
