package home

import (
	"context"
	"errors"
	"reflect"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

type fakeSource struct {
	absent  bool
	summary Summary
	failure error
}

func (f *fakeSource) Offered() bool { return !f.absent }

func (f *fakeSource) Read(context.Context, time.Time) (Summary, error) { return f.summary, f.failure }

var now = time.Unix(10_000, 0)

func TestWhatMattersMostComesFirst(test *testing.T) {
	missing := Summary{Headline: "Host readings incomplete", Note: "Monitor is away."}
	failed := Summary{Headline: "1 workflow needs attention", Tone: "negative", Alerts: make([]Alert, 5), Changing: true}
	for _, example := range []struct {
		summaries   []Summary
		title, tone string
		alerts      int
	}{
		{nil, "All systems healthy", "positive", 0},
		{[]Summary{{}, {}}, "All systems healthy", "positive", 0},
		{[]Summary{missing, {Headline: "later"}}, "Host readings incomplete", "secondary", 0},
		{[]Summary{missing, failed}, "1 workflow needs attention", "negative", shown},
		{[]Summary{{Headline: "first", Tone: "warning", Alerts: make([]Alert, 1)}, failed}, "first", "warning", 1},
	} {
		page := present(example.summaries, now)
		alerts := 0
		if page.Attention != nil {
			alerts = len(page.Attention.Rows)
		}
		if page.Overview.Title != example.title || page.Overview.Tone != example.tone || alerts != example.alerts {
			test.Errorf("%+v", page)
		}
	}
	if page := present([]Summary{missing, failed}, now); page.Wait != 10 || len(page.Overview.Notes) != 1 {
		test.Errorf("%+v", page)
	}
}

func TestTilesOutliveTheirProduct(test *testing.T) {
	source := &fakeSource{
		summary: Summary{Tiles: []screen.Tile{{Title: "Hosts", Value: "—", Detail: "Unavailable"}}},
		failure: errors.New("away"),
	}
	absent := &fakeSource{absent: true, summary: Summary{Headline: "never asked"}}
	front := &front{sources: []Source{absent, source}, last: make([][]screen.Tile, 2)}
	read := func() screen.Tile {
		summaries := front.read(test.Context(), now)
		if len(summaries) != 1 {
			test.Fatalf("%+v", summaries)
		}
		return summaries[0].Tiles[0]
	}
	blank := source.summary
	if tile := read(); tile.Detail != "Unavailable" {
		test.Errorf("%+v", tile)
	}
	source.summary, source.failure = Summary{Tiles: []screen.Tile{{Title: "Hosts", Value: "3/3", Detail: "Healthy"}}}, nil
	latest := read()
	source.summary, source.failure = blank, errors.New("away")
	if tile := read(); tile.Value != "3/3" || tile.Detail != "Last known" {
		test.Errorf("%+v", tile)
	}
	source.summary, source.failure = Summary{Tiles: []screen.Tile{latest}}, nil
	if tile := read(); !reflect.DeepEqual(tile, latest) {
		test.Errorf("%+v", tile)
	}
}
