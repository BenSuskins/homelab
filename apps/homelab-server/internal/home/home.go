// Package home puts what every subject says about itself on the Home screen, and decides
// what matters most.
package home

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"strconv"
	"sync"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

// Alert is one thing that needs attention, with the place in the app that helps.
type Alert struct {
	Title  string `json:"title"`
	Detail string `json:"detail"`
	Tone   string `json:"tone"`
	Button string `json:"button"`
	Opens  string `json:"opens"`
}

// Summary is what one subject has to say.
type Summary struct {
	Tiles []screen.Tile
	// Alerts are worst first.
	Alerts []Alert
	// Headline says what is wrong or missing. It is empty when all is well.
	Headline string
	// Tone goes with the headline when there are alerts.
	Tone string
	// Note explains missing readings.
	Note string
	// Changing means that something is likely to change within seconds.
	Changing bool
}

// Source is a subject with something to say on Home, such as health.
type Source interface {
	// Offered is false when no product stands behind the subject.
	Offered() bool
	// Read returns its summary. With an error, the summary holds tiles without
	// readings, and a headline and note that say so.
	Read(ctx context.Context, now time.Time) (Summary, error)
}

const (
	// patience is shorter than that of the app, so one slow product can't hide the others.
	patience   = 8 * time.Second
	activeWait = 10 * time.Second
	idleWait   = 5 * time.Minute
	// shown is how many alerts fit before they push everything else off the screen.
	shown = 3
)

// Area holds the summary at the top of Home.
func Area(sources ...Source) *addon.Area {
	front := &front{sources: sources, last: make([][]screen.Tile, len(sources))}
	return &addon.Area{
		ID:         "homelab",
		Views:      []addon.View{{Name: "summary", Tab: "home"}},
		Operations: []addon.Operation{{Pattern: "GET /v1/home", Audience: addon.Members, Handle: front.show}},
	}
}

// front remembers the last tiles of every source, to show while its product is away.
type front struct {
	sources []Source
	mutex   sync.Mutex
	last    [][]screen.Tile
}

type page struct {
	// Wait is how many seconds to leave before the next look.
	Wait int `json:"wait"`
	// Updated is in Unix seconds, so that the app can keep saying how long ago it was.
	Updated   int64         `json:"updated"`
	Overview  overview      `json:"overview"`
	Attention *attention    `json:"attention,omitempty"`
	Tiles     []screen.Tile `json:"tiles"`
}

type overview struct {
	Title string   `json:"title"`
	Tone  string   `json:"tone"`
	Notes []string `json:"notes"`
}

type attention struct {
	Heading string  `json:"heading"`
	Rows    []Alert `json:"rows"`
}

func (f *front) show(response http.ResponseWriter, request *http.Request) {
	now := time.Now()
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(present(f.read(request.Context(), now), now)); err != nil {
		slog.ErrorContext(request.Context(), "write home response failed")
	}
}

// read asks every source at once, and leaves out those without a product.
func (f *front) read(ctx context.Context, now time.Time) []Summary {
	ctx, cancel := context.WithTimeout(ctx, patience)
	defer cancel()
	found := make([]*Summary, len(f.sources))
	var group sync.WaitGroup
	for index, source := range f.sources {
		if !source.Offered() {
			continue
		}
		group.Go(func() {
			summary, err := source.Read(ctx, now)
			summary.Tiles = f.remember(index, summary.Tiles, err)
			found[index] = &summary
		})
	}
	group.Wait()
	summaries := make([]Summary, 0, len(found))
	for _, summary := range found {
		if summary != nil {
			summaries = append(summaries, *summary)
		}
	}
	return summaries
}

// remember returns the last known tiles when the latest ones hold no readings.
func (f *front) remember(source int, latest []screen.Tile, failure error) []screen.Tile {
	f.mutex.Lock()
	defer f.mutex.Unlock()
	if failure == nil {
		f.last[source] = latest
		return latest
	}
	if f.last[source] == nil {
		return latest
	}
	tiles := make([]screen.Tile, 0, len(latest))
	for _, tile := range f.last[source] {
		tile.Detail = "Last known"
		tiles = append(tiles, tile)
	}
	return tiles
}

func present(summaries []Summary, now time.Time) page {
	result := page{
		Wait: int(idleWait.Seconds()), Updated: now.Unix(), Tiles: []screen.Tile{},
		Overview: overview{Title: "All systems healthy", Tone: "positive", Notes: []string{}},
	}
	missing := ""
	for _, summary := range summaries {
		result.Tiles = append(result.Tiles, summary.Tiles...)
		if summary.Note != "" {
			result.Overview.Notes = append(result.Overview.Notes, summary.Note)
		}
		if summary.Changing {
			result.Wait = int(activeWait.Seconds())
		}
		if len(summary.Alerts) == 0 {
			if missing == "" {
				missing = summary.Headline
			}
			continue
		}
		if result.Attention == nil {
			result.Overview.Title, result.Overview.Tone = summary.Headline, summary.Tone
			rows := summary.Alerts[:min(shown, len(summary.Alerts))]
			result.Attention = &attention{Heading: "Needs attention", Rows: rows}
		}
	}
	if result.Attention == nil && missing != "" {
		result.Overview.Title, result.Overview.Tone = missing, "secondary"
	}
	return result
}

// Count words a headline, such as "2 hosts need attention".
func Count(number int, one, many string) string {
	if number == 1 {
		return "1 " + one + " needs attention"
	}
	return strconv.Itoa(number) + " " + many + " need attention"
}
