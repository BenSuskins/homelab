package gateway

import (
	"cmp"
	"context"
	"log/slog"
	"maps"
	"net/http"
	"slices"
	"sync"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

const (
	defaultSourceLimit = 10
	feedLimit          = 20
	// The app gives up after 12 seconds. A slow source must fail before that,
	// so the others still reach the phone.
	sourceTimeout = 8 * time.Second
)

type feedEntry struct {
	addon.Activity
	Source string `json:"source"`
}

type activityFeed struct {
	Entries []feedEntry `json:"entries"`
	Failed  []string    `json:"failed"`
}

// feedSource is an addon whose activity view is placed in the layout.
type feedSource struct {
	id         string
	read       func(addon.ActivityRequest) ([]addon.Activity, error)
	connection addon.Connection
	options    map[string]any
	limit      int
}

type sourceResult struct {
	entries []addon.Activity
	headers http.Header
	err     error
}

func (server *server) activity() http.HandlerFunc {
	sources := feedSources(server.config)
	return func(response http.ResponseWriter, request *http.Request) {
		results := make([]sourceResult, len(sources))
		var readers sync.WaitGroup
		for index, source := range sources {
			readers.Go(func() { results[index] = source.load(request) })
		}
		readers.Wait()

		feed := activityFeed{Entries: []feedEntry{}, Failed: []string{}}
		for index, result := range results {
			source := sources[index]
			maps.Copy(response.Header(), result.headers)
			if result.err != nil {
				slog.Warn("activity source failed", "addon", source.id)
				feed.Failed = append(feed.Failed, source.id)
				continue
			}
			feed.add(source, result.entries)
		}
		feed.arrange()
		respond(response, feed)
	}
}

func feedSources(config Config) []feedSource {
	placements := config.Layout.placements()
	var sources []feedSource
	for _, instance := range config.Addons {
		activity := instance.integration.Activity
		if activity == nil {
			continue
		}
		placement, visible := placements[instance.ID+"."+activity.View]
		if !visible {
			continue
		}
		limit, ok := placement.Options["limit"].(int)
		if !ok {
			limit = defaultSourceLimit
		}
		sources = append(sources, feedSource{
			id:         instance.ID,
			read:       activity.Read,
			connection: instance.connection(),
			options:    placement.Options,
			limit:      min(limit, feedLimit),
		})
	}
	return sources
}

func (source feedSource) load(request *http.Request) sourceResult {
	ctx, cancel := context.WithTimeout(request.Context(), sourceTimeout)
	defer cancel()
	headers := http.Header{}
	entries, err := source.read(addon.ActivityRequest{
		Incoming:   request.WithContext(ctx),
		Headers:    headers,
		Connection: source.connection,
		Options:    maps.Clone(source.options),
		Limit:      source.limit,
	})
	return sourceResult{entries, headers, err}
}

func (feed *activityFeed) add(source feedSource, entries []addon.Activity) {
	slices.SortFunc(entries, func(left, right addon.Activity) int { return right.Time.Compare(left.Time) })
	for _, entry := range entries[:min(len(entries), source.limit)] {
		entry.ID = source.id + ":" + entry.ID
		// Swift's ISO 8601 decoder rejects fractional seconds.
		entry.Time = entry.Time.UTC().Truncate(time.Second)
		feed.Entries = append(feed.Entries, feedEntry{entry, source.id})
	}
}

// arrange puts the newest first. The ID settles ties so rows don't swap places between reads.
func (feed *activityFeed) arrange() {
	slices.SortFunc(feed.Entries, func(left, right feedEntry) int {
		return cmp.Or(right.Time.Compare(left.Time), cmp.Compare(left.ID, right.ID))
	})
	feed.Entries = feed.Entries[:min(len(feed.Entries), feedLimit)]
}
