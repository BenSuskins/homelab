package httpapi

import (
	"encoding/json"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

func number(value int) *int { return &value }

func seriesDetails() media.TitleDetails {
	return media.TitleDetails{
		Title:  media.Title{TitleID: media.TitleID{Kind: media.Series, ID: 8}, Name: "Show"},
		Genres: []string{"Crime", "Drama", "Mystery"}, Summary: "TV series · 2024",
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
	if page.Summary != "TV series · 2024 · Crime, Drama" {
		test.Error(page.Summary)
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
	if !page.Filtered || len(page.Sections) != 3 {
		test.Fatalf("%+v", page)
	}
	if request := page.Sections[1].Requests[0]; request.Path != "" || request.Title != "Media request" {
		test.Errorf("%+v", request)
	}
}

func TestRequestsAreGroupedByWhatIsLeft(test *testing.T) {
	now := time.Date(2026, 12, 31, 12, 0, 0, 0, time.UTC)
	half := 0.5
	sections := requestSections([]media.Request{
		{ID: 1, Status: media.Ready, Added: now.AddDate(0, 0, -3)},
		{ID: 2, Status: media.Processing, Seasons: []int{2}, Transfer: &media.Transfer{
			Stage: "Downloading", Fraction: &half, Remaining: 12 * time.Minute,
		}},
		{ID: 3, Status: media.Processing, Seasons: []int{3, 1}, UltraHD: true},
		{ID: 4, Status: media.Issues, Cover: &media.Badge{Label: "Needs attention"}},
	}, now)
	var got []string
	for _, section := range sections {
		for _, request := range section.Requests {
			got = append(got, section.Heading+": "+request.Detail)
		}
	}
	want := []string{
		"Needs attention: Needs attention", "On the way: Season 2 · 12 min left",
		"On the way: 4K · Seasons 1, 3 · Waiting for a release", "Ready: Added 28 Dec",
	}
	if !slices.Equal(got, want) {
		test.Errorf("got %q, want %q", got, want)
	}
}

func TestSuggestionsMixTheShelves(test *testing.T) {
	film := func(id int) media.Title { return media.Title{TitleID: media.TitleID{Kind: media.Movie, ID: id}} }
	page := presentSuggestions([]media.Shelf{
		{Name: "One", Titles: []media.Title{film(1), film(2), film(3)}}, {Name: "Two", Titles: []media.Title{film(4), film(1)}},
	})
	var paths []string
	for _, title := range page.Titles {
		paths = append(paths, title.Path[len("media/titles/movie/"):])
	}
	if strings.Join(paths, "") != "1423" || len(page.Shelves) != 2 {
		test.Errorf("%v %+v", paths, page.Shelves)
	}
}
