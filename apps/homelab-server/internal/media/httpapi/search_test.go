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
	if page.Notice == "" || !page.Target.Action.Disabled || page.Target.Title != "2 of 3 episodes downloaded" {
		test.Errorf("%+v %+v", page, page.Target)
	}
	if page.Seasons[0].Title != "Specials" || page.Seasons[0].State.Label != "Not monitored" ||
		page.Seasons[0].Path != "media/search/tv/5/seasons/0" {
		test.Errorf("%+v", page.Seasons[0])
	}
	if page.Seasons[1].State.Label != "2 of 3" || seasonState(media.HeldSeason{Monitored: true, Aired: 2, Downloaded: 2}) != downloadedState {
		test.Errorf("%+v", page.Seasons[1])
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
			{ID: 12, Number: 4, Name: "Late", Airs: now.AddDate(-1, 0, 0), Monitored: true},
			{ID: 13, Number: 5, Name: "Far", Airs: now.AddDate(1, 0, 0)},
		},
	}, "Finder", now)
	if page.Notice == "" || !page.Target.Action.Disabled || page.Target.Title != "0 of 2 episodes downloaded" {
		test.Errorf("%+v", page)
	}
	out, soon, unknown := page.Episodes[0], page.Episodes[1], page.Episodes[2]
	if out.State.Label != "Not monitored" || out.Action.Path != "media/search/tv/5/episodes/9" || out.Action.Disabled {
		test.Errorf("%+v %+v", out, out.Action)
	}
	if soon.State.Label != "2 May" || soon.Action != nil || unknown.Action != nil {
		test.Errorf("%+v %+v", soon, unknown)
	}
	if late, far := page.Episodes[3], page.Episodes[4]; late.State.Tone != "warning" || far.State.Label != "1 May 2027" {
		test.Errorf("%+v %+v", late, far)
	}
}
