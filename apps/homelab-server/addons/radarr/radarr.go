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

func (s Searcher) Releases(ctx context.Context, target media.Target) ([]media.Release, error) {
	return s.Client.Releases(ctx, movie(target.Record))
}

func (s Searcher) Deliveries(ctx context.Context, record int) ([]media.Delivery, error) {
	if record == 0 {
		return s.Client.Deliveries(ctx, nil)
	}
	return s.Client.Deliveries(ctx, movie(record))
}

func movie(record int) url.Values { return url.Values{"movieId": {strconv.Itoa(record)}} }

func (s Searcher) Replace(ctx context.Context, delivery int) (int, error) {
	return s.Client.Replace(ctx, delivery, func(download servarr.Download) any { return search(download.Movie) })
}

func (s Searcher) Search(ctx context.Context, target media.Target) (int, error) {
	if target.Season != nil || target.Episode != 0 {
		return 0, media.ErrInvalid
	}
	return s.Start(ctx, search(target.Record))
}

type command struct {
	Name   string `json:"name"`
	Movies []int  `json:"movieIds"`
}

func search(record int) command { return command{"MoviesSearch", []int{record}} }
