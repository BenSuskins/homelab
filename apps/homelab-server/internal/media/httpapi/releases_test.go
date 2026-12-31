package httpapi

import (
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

func TestReleasesAskBeforeOverridingARejection(test *testing.T) {
	search := media.ReleaseSearch{Target: media.Target{Kind: media.Movie, Record: 5}, Releases: []media.Release{
		{
			Name: "Good", Source: "Index", Quality: "WEBDL-1080p", Bytes: 3 << 29, Days: 1, Seeders: number(1),
			Downloadable: true,
		},
		{Name: "Huge", Bytes: 700 << 20, Downloadable: true, Rejections: []string{"Too large", "Wrong language"}},
		{Name: "Unknown", Rejections: []string{"Unknown movie"}},
	}}
	page := presentReleases(4, search, "Finder")
	good, huge, unknown := page.Releases[0], page.Rejected.Releases[0], page.Rejected.Releases[1]
	if len(page.Releases) != 1 || page.Rejected.Count != "2" {
		test.Fatalf("%+v", page)
	}
	if good.Title != "Web 1080p" || good.Aside != "1.6 GB" || good.Detail != "1 seeder · 1 day old" ||
		good.Name != "Good" || good.More != "From Index" || good.Action.Path != "media/releases/movie/4/0" {
		test.Errorf("%+v %+v", good, good.Action)
	}
	if huge.Action.Path != "" || huge.Action.Confirm.Actions[0].Path != "media/releases/movie/4/1" ||
		huge.Action.Confirm.Message != "This release was rejected: Too large. Wrong language." {
		test.Errorf("%+v %+v", huge, huge.Action)
	}
	if !unknown.Action.Disabled || page.Progress.Next != "" {
		test.Errorf("%+v %+v", unknown.Action, page.Progress)
	}
}

func TestReleasesPageStopsAtTheLimit(test *testing.T) {
	search := media.ReleaseSearch{Releases: make([]media.Release, shownReleases+1)}
	page := presentReleases(1, search, "Finder")
	if len(page.Releases) != shownReleases || page.Progress.Message != "The best 100 of 101 releases." {
		test.Errorf("%d %+v", len(page.Releases), page.Progress)
	}
	page = presentReleases(1, media.ReleaseSearch{Job: media.Job{Err: media.ErrUnavailable}}, "Finder")
	if page.Progress.Tone != "negative" || page.Releases == nil {
		test.Errorf("%+v", page)
	}
}
