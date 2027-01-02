package gateway

import (
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/eventstore"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/session"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

const eventsToken = "shared-token"

type eventsLab struct {
	test    testing.TB
	gateway *server
	handler http.Handler
	reader  string
	widget  string
}

func newEventsLab(test testing.TB) *eventsLab {
	test.Helper()
	gateway, _ := fixture(test)
	gateway.config.EventsToken = eventsToken
	lab := &eventsLab{test: test, gateway: gateway}
	lab.start(test.TempDir())
	var err error
	lab.reader, lab.widget, err = gateway.sessions.Start(session.Identity{Groups: []string{"household"}}, "")
	if err != nil {
		test.Fatal(err)
	}
	return lab
}

func (lab *eventsLab) start(dir string) {
	lab.test.Helper()
	store, err := eventstore.Open(lab.test.Context(), dir)
	if err != nil {
		lab.test.Fatal(err)
	}
	lab.test.Cleanup(func() {
		if err := store.Close(); err != nil {
			lab.test.Error(err)
		}
	})
	lab.gateway.events = store
	lab.handler = lab.gateway.routes()
}

func (lab *eventsLab) page(cursor string) feedPage {
	lab.test.Helper()
	response := request(lab.handler, "GET", "/v1/events?before="+cursor, lab.reader, "")
	var page feedPage
	if err := json.Unmarshal(response.Body.Bytes(), &page); response.Code != 200 || err != nil {
		lab.test.Fatal(response.Code, err, response.Body.String())
	}
	return page
}

func (lab *eventsLab) deploy(form string) int {
	incoming := httptest.NewRequest("POST", "/v1/events/github", strings.NewReader(form))
	incoming.Header.Set("Authorization", "Bearer "+eventsToken)
	incoming.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	response := httptest.NewRecorder()
	lab.handler.ServeHTTP(response, incoming)
	return response.Code
}

// seed records plain events directly, minutes apart, with the last one newest.
func (lab *eventsLab) seed(from, count int) {
	lab.test.Helper()
	for index := from; index < from+count; index++ {
		at := time.Date(2026, 1, 1, 0, index, 0, 0, time.UTC)
		name := fmt.Sprintf("event %d", index)
		entry := eventstore.Entry{Event: addon.Event{Key: name, Type: "test", Title: name}, Symbol: "star"}
		if err := lab.gateway.events.Record(lab.test.Context(), "test", at, []eventstore.Entry{entry}); err != nil {
			lab.test.Fatal(err)
		}
	}
}

func titles(page feedPage) []string {
	var result []string
	for _, event := range page.Events {
		result = append(result, event.Title)
	}
	return result
}

func TestEventsNeedTheSharedToken(test *testing.T) {
	lab := newEventsLab(test)
	const message = `{"notification_type":"TEST_NOTIFICATION"}`
	for _, testCase := range []struct {
		path, token string
		status      int
	}{
		{"seerr", eventsToken, 204},
		{"seerr", "wrong", 401},
		{"seerr", "", 401},
		{"seerr", lab.reader, 401},
		{"prometheus", eventsToken, 404},
		{"unknown", eventsToken, 404},
	} {
		if code := request(lab.handler, "POST", "/v1/events/"+testCase.path, testCase.token, message).Code; code != testCase.status {
			test.Errorf("%s with %q got %d, expected %d", testCase.path, testCase.token, code, testCase.status)
		}
	}
	lab.gateway.config.EventsToken = ""
	if code := request(lab.handler, "POST", "/v1/events/seerr", "", message).Code; code != 401 {
		test.Error("accepted a message without a configured token", code)
	}
}

func TestEventsAreReadByMembersOnly(test *testing.T) {
	lab := newEventsLab(test)
	for key, status := range map[string]int{lab.reader: 200, lab.widget: 403, eventsToken: 401, "": 401} {
		if code := request(lab.handler, "GET", "/v1/events", key, "").Code; code != status {
			test.Errorf("got %d, expected %d", code, status)
		}
	}
	if code := request(lab.handler, "GET", "/v1/events?before=1-2x", lab.reader, "").Code; code != 400 {
		test.Error("accepted an invalid cursor", code)
	}
	if body := request(lab.handler, "GET", "/v1/events", lab.reader, "").Body.String(); body != `{"events":[]}`+"\n" {
		test.Error("unexpected empty feed", body)
	}
}

func TestDeploymentKeepsOneRow(test *testing.T) {
	lab := newEventsLab(test)
	if code := lab.deploy("run=7&workflow=Update+Homelab&status=running&detail=Fix+search"); code != 204 {
		test.Fatal(code)
	}
	first := lab.page("").Events
	if len(first) != 1 || first[0].Title != "Update Homelab" || first[0].Detail != "Fix search" ||
		first[0].Symbol != "shippingbox" || first[0].Status.Label != "Running" {
		test.Fatal(first)
	}
	if code := lab.deploy("run=7&workflow=Update+Homelab&status=failure&detail=Fix+search"); code != 204 {
		test.Fatal(code)
	}
	second := lab.page("").Events
	if len(second) != 1 || second[0].ID != first[0].ID || second[0].Status.Label != "Failed" {
		test.Fatal(second)
	}
	for _, form := range []string{"", "run=x&workflow=Update&status=success", "run=8&status=success", "run=8&workflow=Update&status=odd"} {
		if code := lab.deploy(form); code != 400 {
			test.Errorf("%q got %d", form, code)
		}
	}
}

func TestSeerrNotifications(test *testing.T) {
	lab := newEventsLab(test)
	send := func(kind, event string) {
		test.Helper()
		body := `{"notification_type":"` + kind + `","event":"` + event + `","subject":"Arrival (2016)",` +
			`"media":{"media_type":"movie"},"request":{"request_id":"5","requestedBy_username":"Alex"},"issue":null}`
		if code := request(lab.handler, "POST", "/v1/events/seerr", eventsToken, body).Code; code != 204 {
			test.Fatal(kind, code)
		}
	}
	send("MEDIA_PENDING", "New Movie Request")
	send("MEDIA_AUTO_APPROVED", "Movie Request Automatically Approved")
	send("MEDIA_AVAILABLE", "Movie Request Now Available")
	send("MEDIA_AVAILABLE", "Movie Request Now Available")
	send("MEDIA_DECLINED", "Movie Request Declined")
	var rows []string
	for _, event := range lab.page("").Events {
		if event.Title != "Arrival (2016)" || event.Detail != "Movie · requested by Alex" {
			test.Error(event)
		}
		rows = append(rows, event.Status.Label)
	}
	if !slices.Equal(rows, []string{"Available", "Requested"}) {
		test.Fatal(rows)
	}
}

func TestFeedPagesStayInStep(test *testing.T) {
	lab := newEventsLab(test)
	lab.seed(0, 65)
	page := lab.page("")
	seen := titles(page)
	if len(seen) != eventsPageSize || seen[0] != "event 64" {
		test.Fatal(seen)
	}
	// New arrivals must not push rows into the next page.
	lab.seed(65, 3)
	for page.Next != "" {
		page = lab.page(page.Next)
		seen = append(seen, titles(page)...)
	}
	if len(seen) != 65 || seen[64] != "event 0" || len(slices.Compact(slices.Sorted(slices.Values(seen)))) != 65 {
		test.Fatal("rows skipped or repeated", len(seen))
	}
}

func TestChangedRowMovesToTheTop(test *testing.T) {
	lab := newEventsLab(test)
	record := func(minute int, key, label string) {
		test.Helper()
		entry := eventstore.Entry{Event: addon.Event{Key: key, Title: key, Status: addon.Component{Label: label}}}
		at := time.Date(2026, 1, 1, 0, minute, 0, 0, time.UTC)
		if err := lab.gateway.events.Record(test.Context(), "test", at, []eventstore.Entry{entry}); err != nil {
			test.Fatal(err)
		}
	}
	record(0, "run", "Running")
	record(1, "other", "Available")
	record(2, "run", "Running")
	if order := titles(lab.page("")); !slices.Equal(order, []string{"other", "run"}) {
		test.Fatal("a repeated message moved its row", order)
	}
	record(3, "run", "Passed")
	if order := titles(lab.page("")); !slices.Equal(order, []string{"run", "other"}) {
		test.Fatal("a changed row stayed put", order)
	}
}

func TestEventsSurviveRestart(test *testing.T) {
	lab := newEventsLab(test)
	dir := test.TempDir()
	lab.start(dir)
	lab.seed(0, 2)
	lab.start(dir)
	if order := titles(lab.page("")); !slices.Equal(order, []string{"event 1", "event 0"}) {
		test.Fatal(order)
	}
}

func TestEventsViewNeedsDataDirectory(test *testing.T) {
	_, data := fixture(test)
	sample, _, found := strings.Cut(string(data), "# Optional. Omit layout")
	if !found {
		test.Fatal("sample layout moved")
	}
	placed := func() bool {
		config, err := loadFixtureConfig([]byte(sample))
		if err != nil {
			test.Fatal(err)
		}
		home := config.Layout.Tabs["home"]
		return home[len(home)-1].View == eventsView
	}
	if !placed() {
		test.Error("feed missing from the default Home tab")
	}
	test.Setenv("HOMELAB_DATA_DIR", "")
	if placed() {
		test.Error("feed offered without storage")
	}
	if _, err := loadFixtureConfig(data); err == nil {
		test.Error("accepted a feed placement without storage")
	}
}

// Run it with: go test -run '^$' -bench . -benchmem ./internal/gateway
func BenchmarkEventsFeed(b *testing.B) {
	lab := newEventsLab(b)
	lab.seed(0, 100)
	for b.Loop() {
		lab.page("")
	}
}
