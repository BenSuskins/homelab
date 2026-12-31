// Package sonarr adapts Sonarr to the media search port, for series.
package sonarr

import (
	"cmp"
	"context"
	"net/url"
	"slices"
	"strconv"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/addons/servarr"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func Definition(area *addon.Area, products *media.Products) addon.Definition {
	return servarr.Definition("sonarr", "SONARR_API_KEY", area, func(connection addon.Connection) {
		products.UseSearcher(media.Series, Searcher{servarr.Client{Product: "Sonarr", Connection: connection}})
	})
}

type Searcher struct{ servarr.Client }

type series struct {
	ID        int
	Monitored bool
	Seasons   []struct {
		SeasonNumber int
		Monitored    bool
		Statistics   struct{ EpisodeFileCount, EpisodeCount int }
	}
}

// Find goes by TheTVDB number, because Sonarr can't look a series up by its TMDB one.
func (s Searcher) Find(ctx context.Context, title media.Title) (*media.Holding, error) {
	if title.TVDB == 0 {
		return nil, nil
	}
	var found []series
	if err := s.Get(ctx, "series", url.Values{"tvdbId": {strconv.Itoa(title.TVDB)}}, &found); err != nil {
		return nil, err
	}
	if len(found) == 0 {
		return nil, nil
	}
	holding := &media.Holding{Record: found[0].ID, Monitored: found[0].Monitored}
	for _, season := range found[0].Seasons {
		holding.Seasons = append(holding.Seasons, media.HeldSeason{
			Number: season.SeasonNumber, Monitored: season.Monitored,
			Aired: season.Statistics.EpisodeCount, Downloaded: season.Statistics.EpisodeFileCount,
		})
	}
	slices.SortFunc(holding.Seasons, func(left, right media.HeldSeason) int {
		return cmp.Compare(left.Number, right.Number)
	})
	return holding, nil
}

// Season is monitored when Sonarr monitors the series and an episode in it. Sonarr ignores
// everything else in a season search.
func (s Searcher) Season(ctx context.Context, record, season int) (media.SeasonHolding, error) {
	var parent series
	if err := s.Get(ctx, "series/"+strconv.Itoa(record), nil, &parent); err != nil {
		return media.SeasonHolding{}, err
	}
	var episodes []struct {
		ID, EpisodeNumber  int
		Title              string
		AirDateUTC         time.Time
		HasFile, Monitored bool
	}
	query := url.Values{"seriesId": {strconv.Itoa(record)}, "seasonNumber": {strconv.Itoa(season)}}
	if err := s.Get(ctx, "episode", query, &episodes); err != nil {
		return media.SeasonHolding{}, err
	}
	holding := media.SeasonHolding{Episodes: make([]media.Episode, 0, len(episodes))}
	for _, episode := range episodes {
		holding.Monitored = holding.Monitored || parent.Monitored && episode.Monitored
		holding.Episodes = append(holding.Episodes, media.Episode{
			ID: episode.ID, Number: episode.EpisodeNumber, Name: episode.Title,
			Monitored: episode.Monitored, Downloaded: episode.HasFile, Airs: episode.AirDateUTC,
		})
	}
	slices.SortFunc(holding.Episodes, func(left, right media.Episode) int {
		return cmp.Compare(left.Number, right.Number)
	})
	return holding, nil
}

func (s Searcher) Releases(ctx context.Context, target media.Target) ([]media.Release, error) {
	switch {
	case target.Episode != 0:
		return s.Client.Releases(ctx, url.Values{"episodeId": {strconv.Itoa(target.Episode)}})
	case target.Season != nil:
		return s.Client.Releases(ctx, url.Values{
			"seriesId": {strconv.Itoa(target.Record)}, "seasonNumber": {strconv.Itoa(*target.Season)},
		})
	default:
		return nil, media.ErrInvalid
	}
}

func (s Searcher) Deliveries(ctx context.Context, record int) ([]media.Delivery, error) {
	if record == 0 {
		return s.Client.Deliveries(ctx, nil)
	}
	return s.Client.Deliveries(ctx, url.Values{"seriesId": {strconv.Itoa(record)}})
}

// Replace looks for the whole season again when the release held several of its episodes.
func (s Searcher) Replace(ctx context.Context, delivery int) (int, error) {
	return s.Client.Replace(ctx, delivery, func(download servarr.Download) any {
		if len(download.Episodes) > 1 && download.Season != nil {
			return command{Name: "SeasonSearch", Series: download.Series, Season: download.Season}
		}
		return command{Name: "EpisodeSearch", Episodes: download.Episodes}
	})
}

type command struct {
	Name     string `json:"name"`
	Series   int    `json:"seriesId,omitempty"`
	Season   *int   `json:"seasonNumber,omitempty"`
	Episodes []int  `json:"episodeIds,omitempty"`
}

func (s Searcher) Search(ctx context.Context, target media.Target) (int, error) {
	switch {
	case target.Episode != 0:
		return s.Start(ctx, command{Name: "EpisodeSearch", Episodes: []int{target.Episode}})
	case target.Season != nil:
		return s.Start(ctx, command{Name: "SeasonSearch", Series: target.Record, Season: target.Season})
	default:
		return s.Start(ctx, command{Name: "SeriesSearch", Series: target.Record})
	}
}
