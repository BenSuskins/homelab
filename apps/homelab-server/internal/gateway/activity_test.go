package gateway

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/session"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// activityProviders answers for GitHub and Seerr on one origin.
type activityProviders struct {
	test        *testing.T
	githubDown  bool
	seerrDown   bool
	seerrCalled atomic.Bool
}

func (fake *activityProviders) ServeHTTP(response http.ResponseWriter, request *http.Request) {
	if strings.HasPrefix(request.URL.Path, "/repos/") {
		fake.github(response, request)
		return
	}
	fake.seerrCalled.Store(true)
	if cookie, err := request.Cookie("connect.sid"); err != nil || cookie.Value != "alex" && cookie.Value != "renewed" {
		fake.test.Error("Seerr was read without the caller's session")
	}
	switch request.URL.Path {
	case "/api/v1/auth/me":
		http.SetCookie(response, &http.Cookie{Name: "connect.sid", Value: "renewed"})
		// Permission 2 is a Seerr admin, who could read everyone's requests.
		writeTestResponse(fake.test, response, `{"id":7,"permissions":2}`)
	case "/api/v1/request":
		if fake.seerrDown {
			response.WriteHeader(http.StatusInternalServerError)
			return
		}
		if request.URL.Query().Get("requestedBy") != "7" {
			fake.test.Error("requests were not limited to the viewer")
		}
		writeTestResponse(fake.test, response, `{"results":[
			{"id":5,"status":2,"createdAt":"2026-01-02T12:00:00.250Z","requestedBy":{"id":7},"media":{"mediaType":"movie","tmdbId":42,"status":5}},
			{"id":4,"status":1,"createdAt":"2026-01-01T09:00:00.000Z","requestedBy":{"id":7},"is4k":true,"media":{"mediaType":"tv","tmdbId":43}},
			{"id":3,"status":1,"createdAt":"2026-01-01T08:00:00.000Z","requestedBy":{"id":8},"media":{"mediaType":"tv","tmdbId":43}}]}`)
	case "/api/v1/movie/42":
		writeTestResponse(fake.test, response, `{"title":"Arrival"}`)
	default:
		response.WriteHeader(http.StatusNotFound)
	}
}

func (fake *activityProviders) github(response http.ResponseWriter, request *http.Request) {
	if fake.githubDown {
		response.WriteHeader(http.StatusInternalServerError)
		return
	}
	if !strings.Contains(request.URL.Path, "/update.yml/") {
		writeTestResponse(fake.test, response, `{"workflow_runs":[]}`)
		return
	}
	writeTestResponse(fake.test, response, `{"workflow_runs":[
		{"id":2,"name":"Update Homelab","display_title":"Update Homelab","status":"in_progress","run_started_at":"2026-01-03T12:00:00Z","updated_at":"2026-01-03T12:01:00Z"},
		{"id":1,"name":"Update Homelab","display_title":"Fix search (#1)","status":"completed","conclusion":"success","run_started_at":"2026-01-01T12:00:00Z","updated_at":"2026-01-01T12:04:01Z"}]}`)
}

func readActivity(test *testing.T, gateway *server, media string) (activityFeed, *httptest.ResponseRecorder) {
	test.Helper()
	user, widget, err := gateway.sessions.Start(session.Identity{Groups: []string{"household"}}, "")
	if err != nil {
		test.Fatal(err)
	}
	handler := gateway.routes()
	if code := request(handler, "GET", "/v1/activity", widget, "").Code; code != http.StatusForbidden {
		test.Errorf("widget got %d", code)
	}
	incoming := httptest.NewRequest(http.MethodGet, "/v1/activity", nil)
	incoming.Header.Set("Authorization", "Bearer "+user)
	incoming.Header.Set("X-Homelab-Media", media)
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, incoming)
	var feed activityFeed
	if response.Code != http.StatusOK {
		test.Fatalf("status = %d", response.Code)
	}
	if err := json.Unmarshal(response.Body.Bytes(), &feed); err != nil {
		test.Fatal(err)
	}
	return feed, response
}

func activityGateway(test *testing.T, fake *activityProviders) *server {
	test.Helper()
	gateway, _ := fixture(test)
	providers := httptest.NewServer(fake)
	test.Cleanup(providers.Close)
	for index := range gateway.config.Addons {
		gateway.config.Addons[index].URL = providers.URL
	}
	return gateway
}

func describe(feed activityFeed) []string {
	rows := []string{}
	for _, entry := range feed.Entries {
		rows = append(rows, strings.Join([]string{entry.ID, entry.Title, entry.Detail, entry.Status.Label}, "|"))
	}
	return rows
}

func TestActivityMergesSourcesNewestFirst(test *testing.T) {
	gateway := activityGateway(test, &activityProviders{test: test})
	feed, response := readActivity(test, gateway, "alex")
	want := []string{
		"github:2|Update Homelab||Running",
		"seerr:5|Arrival|Movie|Available",
		"github:1|Update Homelab|Fix search (#1) · 4m 01s|Passed",
		"seerr:4|Media request|TV series · 4K|Pending",
	}
	if got := describe(feed); !reflect.DeepEqual(got, want) {
		test.Errorf("got %q, want %q", got, want)
	}
	if len(feed.Failed) != 0 || feed.Entries[1].Source != "seerr" {
		test.Errorf("failed = %v, source = %q", feed.Failed, feed.Entries[1].Source)
	}
	if !strings.Contains(response.Body.String(), `"time":"2026-01-02T12:00:00Z"`) {
		test.Error("times must have whole seconds")
	}
	if response.Header().Get("X-Homelab-Media") != "renewed" {
		test.Error("renewed media session was lost")
	}
}

func TestActivitySurvivesOneFailedSource(test *testing.T) {
	for _, testCase := range []struct {
		name   string
		fake   *activityProviders
		failed []string
		rows   int
	}{
		{"GitHub", &activityProviders{test: test, githubDown: true}, []string{"github"}, 2},
		{"Seerr", &activityProviders{test: test, seerrDown: true}, []string{"seerr"}, 2},
		{"both", &activityProviders{test: test, githubDown: true, seerrDown: true}, []string{"github", "seerr"}, 0},
	} {
		test.Run(testCase.name, func(test *testing.T) {
			feed, response := readActivity(test, activityGateway(test, testCase.fake), "alex")
			if !reflect.DeepEqual(feed.Failed, testCase.failed) || len(feed.Entries) != testCase.rows {
				test.Errorf("failed = %v, entries = %q", feed.Failed, describe(feed))
			}
			if response.Header().Get("X-Homelab-Media") != "renewed" {
				test.Error("renewed media session was lost")
			}
		})
	}
}

func TestActivityWithoutMediaSession(test *testing.T) {
	fake := &activityProviders{test: test}
	feed, _ := readActivity(test, activityGateway(test, fake), "")
	if len(feed.Entries) != 2 || len(feed.Failed) != 0 || fake.seerrCalled.Load() {
		test.Errorf("failed = %v, entries = %q, Seerr called = %t", feed.Failed, describe(feed), fake.seerrCalled.Load())
	}
}

func TestActivityFollowsLayout(test *testing.T) {
	gateway := activityGateway(test, &activityProviders{test: test})
	gateway.config.Layout.Tabs["home"] = []Placement{
		{View: "github.activity", Options: map[string]any{"limit": 1, "show_duration": false}},
	}
	feed, _ := readActivity(test, gateway, "alex")
	if got := describe(feed); !reflect.DeepEqual(got, []string{"github:2|Update Homelab||Running"}) {
		test.Errorf("got %q", got)
	}
	gateway.config.Layout.Tabs["home"] = nil
	feed, response := readActivity(test, gateway, "alex")
	if len(feed.Entries) != 0 || response.Body.String() != `{"entries":[],"failed":[]}`+"\n" {
		test.Errorf("got %s", response.Body)
	}
}

func TestActivityLimitsAndTies(test *testing.T) {
	now := time.Now()
	source := feedSource{id: "lab", limit: 15}
	var entries []addon.Activity
	for index := range 30 {
		entries = append(entries, addon.Activity{ID: fmt.Sprintf("%02d", index), Time: now.Add(time.Duration(index) * time.Minute)})
	}
	var feed activityFeed
	feed.add(source, entries)
	if len(feed.Entries) != 15 || feed.Entries[0].ID != "lab:29" {
		test.Fatalf("source kept %d entries from %q", len(feed.Entries), feed.Entries[0].ID)
	}
	feed.add(feedSource{id: "other", limit: 15}, []addon.Activity{{ID: "tie", Time: now.Add(29 * time.Minute)}})
	feed.add(feedSource{id: "more", limit: 15}, entries)
	feed.arrange()
	if len(feed.Entries) != feedLimit {
		test.Fatalf("feed kept %d entries", len(feed.Entries))
	}
	for index, want := range []string{"lab:29", "more:29", "other:tie"} {
		if feed.Entries[index].ID != want {
			test.Errorf("entry %d = %q, want %q", index, feed.Entries[index].ID, want)
		}
	}
}

func TestSlowActivitySourceTimesOut(test *testing.T) {
	synctest.Test(test, func(test *testing.T) {
		source := feedSource{id: "slow", read: func(request addon.ActivityRequest) ([]addon.Activity, error) {
			<-request.Incoming.Context().Done()
			return nil, request.Incoming.Context().Err()
		}}
		started := time.Now()
		result := source.load(httptest.NewRequestWithContext(context.Background(), http.MethodGet, "/v1/activity", nil))
		if result.err == nil || time.Since(started) != sourceTimeout {
			test.Errorf("err = %v after %s", result.err, time.Since(started))
		}
	})
}
