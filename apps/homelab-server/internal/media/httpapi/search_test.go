package httpapi

import (
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

func TestSearchPageExplainsWhatItCannotDo(test *testing.T) {
	if page := presentSearch(media.Movie, nil, "Finder"); page.Target != nil || page.Notice == "" {
		test.Errorf("offers a search for a title that isn't there: %+v", page)
	}
	page := presentSearch(media.Series, &media.Holding{Record: 5, Seasons: []media.HeldSeason{
		{Number: 0}, {Number: 1, Monitored: true, Aired: 3, Downloaded: 2},
	}}, "Finder")
	if page.Notice == "" || !page.Target.Search.Disabled || page.Target.Detail != "2 of 3 episodes downloaded" {
		test.Errorf("%+v %+v", page, page.Target)
	}
	if page.Seasons[0].Title != "Specials" || page.Seasons[0].Detail != notMonitored ||
		page.Seasons[0].Path != "media/search/tv/5/seasons/0" {
		test.Errorf("%+v", page.Seasons[0])
	}
}

func TestSeasonPageOnlySearchesForAiredEpisodes(test *testing.T) {
	now := time.Date(2026, 5, 1, 0, 0, 0, 0, time.UTC)
	number := 2
	page := presentSeason(media.Target{Kind: media.Series, Record: 5, Season: &number}, media.SeasonHolding{
		Episodes: []media.Episode{
			{ID: 9, Number: 1, Name: "Out", Airs: now.AddDate(0, 0, -1)},
			{ID: 10, Number: 2, Name: "Soon", Airs: now.AddDate(0, 0, 1), Monitored: true},
			{ID: 11, Number: 3, Name: "TBA", Monitored: true},
		},
	}, "Finder", now)
	if page.Notice == "" || !page.Target.Search.Disabled || page.Target.Detail != "0 of 1 episodes downloaded" {
		test.Errorf("%+v", page)
	}
	out, soon, unknown := page.Episodes[0], page.Episodes[1], page.Episodes[2]
	if out.Detail != "Missing · not monitored" || out.Search.Path != "media/search/tv/5/episodes/9" || out.Search.Disabled {
		test.Errorf("%+v %+v", out, out.Search)
	}
	if soon.Detail != "Airs 2 May 2026" || soon.Search != nil || unknown.Search != nil {
		test.Errorf("%+v %+v", soon, unknown)
	}
}
