package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/logs"
	"github.com/coder/websocket"
	"github.com/go-chi/chi/v5"
)

var plex = map[string]string{"host": "Media", "container": "plex"}

var snapshot = logs.Snapshot{
	Entries: []logs.Entry{
		{Time: time.Unix(10, 0), Labels: plex, Raw: `ts=1790000000 level=error msg="Disk full" free=0 used=`},
		{Time: time.Unix(20, 5e6), Raw: "Ready"},
	},
	Hosts: []string{"Media"}, Containers: []string{"plex"},
}

func TestPageListsTheNewestLineFirst(test *testing.T) {
	shown := present(snapshot, selection{window: "hour", host: "Gone"})
	if shown.Detail != "1 container · latest activity first" || shown.Range.Selected != "hour" ||
		shown.List.Summary != "2 lines" || shown.List.Count != 2 || shown.List.Clear != "" {
		test.Errorf("%+v", shown)
	}
	if hosts := shown.Filters[0].Options; len(hosts) != 3 || hosts[0].Label != "All hosts" || hosts[1].Value != "Gone" {
		test.Error(hosts)
	}
	ready, full := shown.List.Rows[0], shown.List.Rows[1]
	if ready.Message != "Ready" || !ready.Code || ready.Written != 20.005 || ready.Source != "" ||
		ready.Detail.Isolate != nil || len(ready.Detail.Tables) != 0 || ready.Detail.Note != "inferred" {
		test.Errorf("%+v", ready)
	}
	if full.Level.Tone != "negative" || full.Source != "Media · plex" || full.Written != 1790000000 ||
		full.Detail.Isolate.Value != "plex" || len(full.Detail.Readings) != 3 || full.Detail.Tables[0].Count != "2" ||
		full.Detail.Tables[1].Rows[0].Key != "container" || full.ID == ready.ID {
		test.Errorf("%+v", full)
	}
}

func TestListSaysWhyItIsEmpty(test *testing.T) {
	lines := logs.Lines(snapshot.Entries)
	filtered := presentList(lines, lines, selection{filter: logs.Filter{Level: logs.Debug}})
	if filtered.Summary != "0 of 2 lines" || filtered.Empty.Title != "Nothing matches these filters" || filtered.Clear == "" {
		test.Errorf("%+v", filtered)
	}
	if debug, info := filtered.Levels[4], filtered.Levels[3]; debug.Disabled || !debug.Selected || info.Count != 1 {
		test.Errorf("%+v", filtered.Levels)
	}
	if quiet := presentList(nil, nil, selection{}); quiet.Empty.Title != "No logs in this window" || quiet.Clear != "" ||
		!quiet.Levels[1].Disabled {
		test.Errorf("%+v", quiet)
	}
}

// tail sends one line again and one new line after the first read.
type tail struct{ failure error }

func (tail) Name() string { return "Logbook" }

func (t tail) Read(context.Context, logs.Query) (logs.Snapshot, error) { return snapshot, t.failure }

func (t tail) Follow(ctx context.Context, _ logs.Query, ready func() error, receive func([]logs.Entry) error) error {
	if err := ready(); err != nil {
		return err
	}
	if err := receive([]logs.Entry{snapshot.Entries[1], {Time: time.Unix(30, 0), Raw: "[warn] Hot"}}); err != nil {
		return err
	}
	<-ctx.Done()
	return ctx.Err()
}

func serve(test *testing.T, source logs.Source) string {
	test.Helper()
	products := new(logs.Products)
	if source != nil {
		products.UseSource(source)
	}
	routes := chi.NewRouter()
	for _, operation := range Area(products).Operations {
		routes.HandleFunc(operation.Pattern, operation.Handle)
	}
	server := httptest.NewServer(routes)
	test.Cleanup(server.Close)
	return server.URL
}

func TestLiveStartsWithTheListAndThenAddsToIt(test *testing.T) {
	ctx, cancel := context.WithTimeout(test.Context(), 5*time.Second)
	defer cancel()
	socket, _, err := websocket.Dial(ctx, serve(test, tail{})+"/v1/logs/live?level=warning", nil)
	if err != nil {
		test.Fatal(err)
	}
	defer func() {
		if err := socket.CloseNow(); err != nil {
			test.Log(err)
		}
	}()
	next := func() (update list) {
		_, data, err := socket.Read(ctx)
		if err != nil || json.Unmarshal(data, &update) != nil {
			test.Fatal(err)
		}
		return update
	}
	if first := next(); first.Count != 0 || first.Empty == nil || first.Summary != "0 of 2 lines" {
		test.Errorf("%+v", first)
	}
	if second := next(); second.Count != 1 || len(second.Rows) != 1 || second.Rows[0].Message != "Hot" ||
		second.Empty != nil || second.Summary != "1 of 3 lines" {
		test.Errorf("%+v", second)
	}
}

func TestFailuresHaveWords(test *testing.T) {
	broken := serve(test, tail{errors.New("offline")})
	for url, want := range map[string]string{
		broken + "/v1/logs":             "Logbook is unavailable.",
		broken + "/v1/logs/live":        "Logbook is unavailable.",
		serve(test, nil) + "/v1/logs":   "does not offer logs",
		broken + "/v1/logs?window=year": "not available",
	} {
		request, err := http.NewRequestWithContext(test.Context(), http.MethodGet, url, nil)
		if err != nil {
			test.Fatal(err)
		}
		response, err := http.DefaultClient.Do(request)
		if err != nil {
			test.Fatal(err)
		}
		var body struct{ Message string }
		if err := json.NewDecoder(response.Body).Decode(&body); err != nil || !strings.Contains(body.Message, want) {
			test.Errorf("%s said %q", url, body.Message)
		}
		if err := response.Body.Close(); err != nil {
			test.Error(err)
		}
	}
}
