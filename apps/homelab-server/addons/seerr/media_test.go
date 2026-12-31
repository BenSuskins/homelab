package seerr

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addontest"
)

type mediaFake struct {
	routes  map[string]string
	deletes []string
	reads   []string
}

func (fake *mediaFake) ServeHTTP(response http.ResponseWriter, request *http.Request) {
	if request.Method == "DELETE" {
		fake.deletes = append(fake.deletes, request.URL.RequestURI())
	} else {
		fake.reads = append(fake.reads, request.URL.Path)
	}
	if request.URL.Path == "/api/v1/request" && request.URL.Query().Get("requestedBy") != "7" {
		response.WriteHeader(403)
		return
	}
	body, ok := fake.routes[strings.TrimPrefix(request.URL.Path, "/api/v1/")]
	if !ok {
		response.WriteHeader(404)
		return
	}
	if _, err := io.WriteString(response, body); err != nil {
		return
	}
}

func (fake *mediaFake) run(test *testing.T, method, path string, status int, target any) {
	test.Helper()
	connection := addon.Connection{Origin: "https://media.test", Transport: addontest.InMemory{Service: fake}}
	routes := http.NewServeMux()
	for _, operation := range legacyRoutes(connection, func(context.Context, media.LibraryAccess) []media.TitleID {
		return []media.TitleID{{Kind: media.Movie, ID: 10}}
	}) {
		routes.HandleFunc(operation.Pattern, operation.Handle)
	}
	request := httptest.NewRequest(method, "/v1/addons/seerr/"+path, nil)
	request.Header.Set("X-Homelab-Library", "viewer")
	response := httptest.NewRecorder()
	routes.ServeHTTP(response, request)
	if response.Code != status {
		test.Fatalf("%s: got %d, want %d (%s)", path, response.Code, status, response.Body)
	}
	if target != nil {
		if err := json.Unmarshal(response.Body.Bytes(), target); err != nil {
			test.Fatal(err)
		}
	}
}

func TestRankedPicks(test *testing.T) {
	fake := mediaFake{routes: map[string]string{
		"auth/me": `{"id":7}`,
		"request": `{"results":[{"status":2,"media":{"mediaType":"movie","tmdbId":8}},
        {"status":3,"media":{"mediaType":"movie","tmdbId":12}}]}`,
		"movie/10":                 `{"title":"Seen"}`,
		"movie/10/recommendations": `{"results":[{"id":9,"title":"Top"},{"id":1,"title":"Taken elsewhere"},{"id":8,"title":"Requested"}]}`,
		"movie/8":                  `{"title":"Arrival","genres":[{"id":18,"name":"Drama"}]}`,
		"movie/8/recommendations": `{"results":[{"id":9,"title":"Duplicate"},{"id":12,"title":"Declined"},
        {"id":6,"title":"Available","mediaInfo":{"status4k":5}},{"id":3,"title":"Third","voteAverage":7,"voteCount":30},
        {"id":4,"title":"Fourth","voteAverage":8,"voteCount":500},{"id":5,"title":"Fifth","voteAverage":8,"voteCount":100},
        {"id":7,"title":"Next"}]}`,
		"discover/movies/genre/18": `{"results":[{"id":1,"title":"Taken","mediaInfo":{"requests":[{"status":1}]}},
        {"id":10,"title":"Watched"},{"id":11,"title":"Genre"}]}`,
	}}
	var rows []shelf
	fake.run(test, "GET", "picks", 200, &rows)
	var labels []string
	var ids []int
	for _, row := range rows {
		labels = append(labels, row.Title)
		for _, item := range row.Titles {
			ids = append(ids, item.ID)
		}
	}
	if !reflect.DeepEqual(
		labels,
		[]string{
			"Because you watched Seen",
			"Because you requested Arrival",
			"More Drama · Movies",
			"Hidden gems",
		},
	) ||
		!reflect.DeepEqual(ids, []int{9, 7, 11, 3, 4, 5}) {
		test.Fatalf("%v %v", labels, ids)
	}
	delete(fake.routes, "movie/10")
	fake.run(test, "GET", "picks", 200, &rows)
	if len(rows) == 0 || rows[0].ID != "requested" {
		test.Fatalf("lost request fallback: %v", rows)
	}
}

func TestArrivalMatchAndBadges(test *testing.T) {
	fake := mediaFake{routes: map[string]string{"search": `{"results":[
    {"mediaType":"person","id":4,"name":"Dune"},
    {"mediaType":"movie","id":1,"title":"Dune","mediaInfo":{"status":5}},
    {"mediaType":"tv","id":2,"name":"Dúne","mediaInfo":{"requests":[{"status":3},{"status":1}]}}]}`}}
	var page struct{ Results []card }
	fake.run(test, "GET", "match?title=DUNE&series=1", 200, &page)
	if len(page.Results) != 1 || page.Results[0].ID != 2 || page.Results[0].Badge.Label != "Pending" {
		test.Fatalf("%+v", page)
	}
	fake.run(test, "GET", "search?query=Dune", 200, &page)
	if len(page.Results) != 2 || page.Results[0].Badge.Label != "Available" {
		test.Fatalf("%+v", page)
	}
}

func TestSearchEncodesReservedCharacters(test *testing.T) {
	var sent []string
	service := http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		sent = append(sent, request.URL.RawQuery)
		if _, err := io.WriteString(response, `{"results":[]}`); err != nil {
			test.Error(err)
		}
	})
	provider := client{
		addon.Connection{Origin: "https://media.test", Transport: addontest.InMemory{Service: service}},
	}
	for path, target := range map[string]string{
		"search": "/?query=The%20legend%20of%20Zelda%20%2B%20more",
		"match":  "/?title=The%20legend%20of%20Zelda%20%2B%20more",
	} {
		request := httptest.NewRequest("GET", target, nil)
		response := httptest.NewRecorder()
		provider.catalog(path)(response, request)
		if response.Code != 200 {
			test.Fatalf("%s: got %d", path, response.Code)
		}
	}
	const expected = "query=The%20legend%20of%20Zelda%20%2B%20more"
	if !reflect.DeepEqual(sent, []string{expected, expected}) {
		test.Fatal(sent)
	}
}

func TestPresentationAndRevalidation(test *testing.T) {
	fake := mediaFake{routes: map[string]string{
		"auth/me": `{"id":7,"permissions":2}`,
		"tv/8": `{"id":8,"name":"Show","firstAirDate":"2025-01-01","episodeRunTime":[42],
        "seasons":[{"seasonNumber":1},{"seasonNumber":2},{"seasonNumber":3}],
        "mediaInfo":{"id":99,"status":4,"status4k":5,"requests":[{"id":2},{"id":1}]}}`,
		"request/1": `{"id":1,"status":1,"serverId":4,"profileId":5,"requestedBy":{"id":7},
        "seasons":[{"seasonNumber":1}],"media":{"mediaType":"tv","tmdbId":8,"status":4}}`,
		"request/2":        `{"id":2,"status":2,"is4k":true,"seasons":[{"seasonNumber":2}],"media":{"mediaType":"tv","tmdbId":8}}`,
		"service/sonarr":   `[{"id":4,"is4k":false,"activeProfileId":5}]`,
		"service/sonarr/4": `{"profiles":[{"id":5,"name":"HD"}]}`,
		"media/99/file":    "", "media/99": "",
	}}
	var plan presentation
	fake.run(test, "GET", "presentation/tv/8", 200, &plan)
	if plan.Current.ID != 1 || !plan.More || !plan.Edit || plan.DeleteRequest || *plan.DeleteTitle != 99 ||
		len(
			plan.Remaining,
		) != 1 || plan.Remaining[0].Number != 3 || plan.Quality != "HD" || len(plan.Profiles) != 1 ||
		plan.Summary != "TV series · 2025 · 42 min per episode" {
		test.Fatalf("%+v", plan)
	}
	var selected presentation
	fake.run(test, "GET", "presentation/tv/8?selected=2", 200, &selected)
	if selected.Current.ID != 2 || selected.Edit {
		test.Fatalf("%+v", selected)
	}
	const deletion = "presentation/tv/8?record=99"
	fake.routes["auth/me"] = `{"id":7,"permissions":0}`
	fake.run(test, "DELETE", deletion, 409, nil)
	var owner presentation
	fake.run(test, "GET", "presentation/tv/8", 200, &owner)
	if !owner.Edit || !owner.DeleteRequest || owner.DeleteTitle != nil || len(owner.Profiles) > 0 {
		test.Fatalf("%+v", owner)
	}
	fake.routes["auth/me"] = `{"id":7,"permissions":2}`
	fake.run(test, "DELETE", "presentation/tv/8?record=12", 409, nil)
	fake.reads = nil
	fake.run(test, "DELETE", deletion, 204, nil)
	if !reflect.DeepEqual(fake.reads, []string{"/api/v1/auth/me", "/api/v1/tv/8"}) {
		test.Fatal(fake.reads)
	}
	if !reflect.DeepEqual(
		fake.deletes,
		[]string{"/api/v1/media/99/file?is4k=false", "/api/v1/media/99/file?is4k=true", "/api/v1/media/99"},
	) {
		test.Fatal(fake.deletes)
	}
}

func TestRequestCounts(test *testing.T) {
	rows := []mediaRequest{
		{Category: "pending"},
		{Category: "processing"},
		{Category: "ready"},
		{Category: "issue"},
		{Category: "issue"},
		{Category: "unknown"},
	}
	if got := summarize(rows); got != "1 pending · 1 processing · 1 ready · 2 need attention · 1 unknown" {
		test.Fatal(got)
	}
}

func TestDeleteRequiresUnambiguousDefault(test *testing.T) {
	fake := mediaFake{routes: map[string]string{
		"auth/me":      `{"permissions":2}`,
		"movie/1":      `{"id":1,"mediaInfo":{"id":9,"serviceId":0,"status":5}}`,
		"media/9/file": "", "media/9": "",
	}}
	const path = "presentation/movie/1?record=9"
	fake.run(test, "DELETE", path, 409, nil)
	fake.routes["service/radarr"] = `[{"id":0,"isDefault":true,"is4k":true}]`
	fake.run(test, "DELETE", path, 409, nil)
	if len(fake.deletes) > 0 {
		test.Fatal(fake.deletes)
	}
	fake.routes["service/radarr"] = `[{"id":0,"isDefault":true}]`
	fake.run(test, "DELETE", path, 204, nil)
}

func TestOptionalLookupRotatesCookieWithoutCommittingResponse(test *testing.T) {
	service := http.HandlerFunc(func(response http.ResponseWriter, request *http.Request) {
		if request.Header.Get("Authorization") != "" {
			test.Error("forwarded app credential")
		}
		switch request.URL.Path {
		case "/api/v1/auth/me":
			writeTestResponse(test, response, `{"id":7}`)
		case "/api/v1/request":
			http.SetCookie(response, &http.Cookie{Name: "connect.sid", Value: "rotated"})
			http.Error(response, "optional request unavailable", http.StatusServiceUnavailable)
		case "/api/v1/movie/10":
			if request.Header.Get("Cookie") != "connect.sid=rotated" {
				test.Error("missed rotated cookie")
			}
			writeTestResponse(test, response, `{"title":"Arrival"}`)
		case "/api/v1/movie/10/recommendations":
			writeTestResponse(test, response, `{"results":[{"id":11,"title":"Contact"}]}`)
		default:
			test.Errorf("unexpected route %s", request.URL)
		}
	})
	provider := client{
		addon.Connection{Origin: "https://media.test", Transport: addontest.InMemory{Service: service}},
	}
	request := httptest.NewRequest("GET", "/", nil)
	request.Header.Set("Authorization", "Bearer app-session")
	response := httptest.NewRecorder()
	provider.picks(
		response,
		request,
		func(context.Context, media.LibraryAccess) []media.TitleID {
			return []media.TitleID{{Kind: media.Movie, ID: 10}}
		},
	)
	if response.Code != 200 || response.Result().Header.Get("X-Homelab-Media") != "rotated" ||
		!json.Valid(response.Body.Bytes()) ||
		!strings.Contains(response.Body.String(), "Contact") {
		test.Fatal(response.Code, response.Header(), response.Body)
	}
}

func TestCatalogueDetails(test *testing.T) {
	fake := mediaFake{routes: map[string]string{
		"auth/me": `{"id":7}`,
		"movie/8": `{"id":8,"title":"Film","releaseDate":"2025-01-01","runtime":61,"backdropPath":"/b.jpg","genres":[{"id":1,"name":"Drama"}],
        "credits":{"cast":[{"name":"Ann","character":"Bo","profilePath":"/a.jpg"}]},
        "relatedVideos":[{"site":"Vimeo","type":"Trailer","key":"no"},{"site":"YouTube","type":"Trailer","key":"a b"}],
        "mediaInfo":{"id":99,"status":3,"requests":[{"id":1}]}}`,
		"request/1": `{"id":1,"status":1,"requestedBy":{"id":7},"media":{"mediaType":"movie","tmdbId":8}}`,
	}}
	catalogue := Catalogue{client{addon.Connection{Origin: "https://media.test", Transport: addontest.InMemory{Service: &fake}}}}
	details, err := catalogue.Details(test.Context(), &media.Session{}, media.TitleID{Kind: media.Movie, ID: 8}, 0)
	if err != nil {
		test.Fatal(err)
	}
	if details.Name != "Film" || details.Backdrop != "/b.jpg" || details.Genres[0] != "Drama" ||
		details.Cast[0] != (media.CastMember{Name: "Ann", Character: "Bo", Photo: "/a.jpg"}) ||
		details.Trailer != "https://www.youtube.com/watch?v=a+b" || details.Summary != "Movie · 2025 · 1 hr 1 min" {
		test.Errorf("%+v", details)
	}
	if details.Request.ID != 1 || !details.CanDeleteRequest || details.Record != nil {
		test.Errorf("%+v", details)
	}
}

func TestCatalogueExplainsRefusals(test *testing.T) {
	for _, refusal := range []struct {
		failure rejection
		reason  error
	}{
		{rejection{401, []byte(`{"message":"unauthorized"}`)}, media.ErrSignedOut},
		{rejection{401, []byte(`{"message":"` + deleteDenied + `"}`)}, media.ErrNoAccess},
		{rejection{status: 409}, media.ErrChanged},
		{rejection{500, []byte("oops")}, media.ErrUnavailable},
	} {
		if err := explain(refusal.failure); !errors.Is(err, refusal.reason) {
			test.Errorf("%d became %v", refusal.failure.status, err)
		}
	}
}
