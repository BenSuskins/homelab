package httpapi

import (
	"encoding/json"
	"strings"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

func number(value int) *int { return &value }

func seriesDetails() media.TitleDetails {
	return media.TitleDetails{
		Title:          media.Title{TitleID: media.TitleID{Kind: media.Series, ID: 8}, Name: "Show"},
		Request:        &media.Request{ID: 5, Seasons: []int{1}, Quality: number(9)},
		SeasonsHeading: "Requested seasons", Requested: []media.Season{{Number: 0, Name: "Extras"}},
		RequestLabel: "Request more seasons", More: true, RequestQuality: number(9),
		Remaining: []media.Season{{Number: 2, Episodes: number(1)}},
		Qualities: []media.Quality{{ID: 4, Name: "HD"}}, DefaultQuality: "Service default",
		EditableSeasons: []int{1, 2}, CanEdit: true, Record: number(99),
	}
}

func TestTitlePageOffersWhatIsLeft(test *testing.T) {
	page := presentDetails(seriesDetails(), "Catalogue")
	if page.Seasons.Rows[0].Title != "Specials" || page.Request.Path != "media/titles/tv/8/request" {
		test.Fatalf("%+v %+v", page.Seasons, page.Request)
	}
	// The rest of a series keeps the quality of what was requested first.
	if len(page.Request.Quality.Options) != 0 || *page.Request.Quality.Selected != 9 {
		test.Errorf("quality %+v", page.Request.Quality)
	}
	if page.Request.Seasons.All != "" || page.Request.Seasons.Options[0].Detail != "1 episode" {
		test.Errorf("seasons %+v", page.Request.Seasons)
	}
	edit := page.Manage.Edit
	if edit.Path != "media/requests/5" || len(edit.Seasons.Options) != 2 || edit.Seasons.Selected[0] != 1 {
		test.Errorf("edit %+v", edit)
	}
	if last := edit.Quality.Options[len(edit.Quality.Options)-1]; last.Label != "Current profile" || *last.Value != 9 {
		test.Errorf("unknown quality is missing: %+v", edit.Quality)
	}
	if removal := page.Manage.Actions[0]; removal.Path != "" ||
		removal.Confirm.Actions[0].Path != "media/titles/tv/8/delete/99" {
		test.Errorf("deletes without asking: %+v", removal)
	}
	encoded, err := json.Marshal(page)
	if err != nil || !strings.Contains(string(encoded), `"options":[]`) {
		test.Error(err, string(encoded))
	}
}

func TestTitlePageWithNothingToDo(test *testing.T) {
	page := presentDetails(media.TitleDetails{Notice: "All requested."}, "Catalogue")
	if page.Request != nil || page.Manage != nil || page.Status != nil || page.Notice == "" {
		test.Errorf("%+v", page)
	}
}

func TestRequestsPageSaysWhatItLeavesOut(test *testing.T) {
	found := media.RequestPage{
		Requests: []media.Request{{ID: 1}}, Breakdown: "1 pending · 2 ready", Next: 100, More: true, SeesEveryone: true,
	}
	page := presentRequests(media.RequestQuery{Everyone: true, Status: media.Issues}, found)
	if page.Next != "media/requests?kind=all&offset=100&scope=all&status=issues" {
		test.Error(page.Next)
	}
	if page.Summary != (requestsSummary{Count: "1+", Headline: "1 pending", Detail: "Latest 1: 1 pending · 2 ready"}) {
		test.Errorf("%+v", page.Summary)
	}
	if page.Requests[0].Path != "" || page.Requests[0].Title != "Media request" {
		test.Errorf("%+v", page.Requests[0])
	}
}
