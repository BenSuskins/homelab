package loki

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"maps"
	"net/http"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/logs"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/coder/websocket"
)

// Definition puts Loki behind the log port.
func Definition(area *addon.Area, products *logs.Products) addon.Definition {
	return addon.Definition{
		ID:    "loki",
		Areas: []*addon.Area{area},
		Views: []addon.View{{Name: "logs", Tab: "health"}},
		Configure: addon.Service(func(connection addon.Connection) []addon.Operation {
			products.UseSource(client{connection})
			return nil
		}),
	}
}

// client adapts Loki to the log port.
type client struct{ addon.Connection }

func (client) Name() string { return "Loki" }

func selector(query logs.Query) string {
	var labels []string
	if query.Host != "" {
		labels = append(labels, "host="+strconv.Quote(query.Host))
	}
	if query.Container != "" {
		labels = append(labels, "container="+strconv.Quote(query.Container))
	}
	if len(labels) == 0 {
		return `{container=~".+"}`
	}
	return "{" + strings.Join(labels, ", ") + "}"
}

type stream struct {
	Labels map[string]string   `json:"stream"`
	Values [][]json.RawMessage `json:"values"`
}

func entries(streams []stream) []logs.Entry {
	rows := []logs.Entry{}
	for _, source := range streams {
		for _, pair := range source.Values {
			var raw, line string
			if len(pair) < 2 || json.Unmarshal(pair[0], &raw) != nil || json.Unmarshal(pair[1], &line) != nil {
				continue
			}
			nanos, err := strconv.ParseInt(raw, 10, 64)
			if err != nil {
				continue
			}
			rows = append(rows, logs.Entry{Time: time.Unix(0, nanos), Labels: source.Labels, Raw: line})
		}
	}
	sort.SliceStable(
		rows,
		func(first, second int) bool { return rows[first].Time.Before(rows[second].Time) },
	)
	return rows
}

func fetch[Data any](ctx context.Context, provider client, path string, params url.Values) (Data, error) {
	var payload struct {
		Status string
		Data   Data
	}
	endpoint := provider.Origin + "/loki/api/v1/" + path + "?" + params.Encode()
	request, err := http.NewRequestWithContext(ctx, "GET", endpoint, nil)
	if err != nil {
		return payload.Data, err
	}
	response, err := provider.Transport.RoundTrip(request)
	if err != nil {
		return payload.Data, err
	}
	defer func() {
		if err := response.Body.Close(); err != nil {
			slog.ErrorContext(ctx, "failed to close connection")
		}
	}()
	err = json.NewDecoder(io.LimitReader(response.Body, 16<<20)).Decode(&payload)
	if response.StatusCode != 200 || err != nil || payload.Status != "success" {
		return payload.Data, errors.New("log query failed")
	}
	return payload.Data, nil
}

func (provider client) Read(ctx context.Context, query logs.Query) (logs.Snapshot, error) {
	now := time.Now()
	window := url.Values{
		"start": {strconv.FormatInt(now.Add(-query.Window).UnixNano(), 10)},
		"end":   {strconv.FormatInt(now.UnixNano(), 10)},
	}
	params := maps.Clone(window)
	params.Set("query", selector(query))
	params.Set("limit", strconv.Itoa(logs.Limit))
	params.Set("direction", "backward")
	data, err := fetch[struct{ Result []stream }](ctx, provider, "query_range", params)
	if err != nil {
		return logs.Snapshot{}, err
	}
	if data.Result == nil {
		return logs.Snapshot{}, errors.New("log query returned no result")
	}
	hosts, err := fetch[[]string](ctx, provider, "label/host/values", window)
	if err != nil {
		slog.WarnContext(ctx, "loki host labels unavailable")
	}
	containers, err := fetch[[]string](ctx, provider, "label/container/values", window)
	if err != nil {
		slog.WarnContext(ctx, "loki container labels unavailable")
	}
	return logs.Snapshot{Entries: entries(data.Result), Hosts: hosts, Containers: containers}, nil
}

func (provider client) Follow(
	ctx context.Context, query logs.Query, ready func() error, receive func([]logs.Entry) error,
) error {
	params := url.Values{
		"query": {selector(query)},
		"start": {strconv.FormatInt(time.Now().UnixNano(), 10)},
		"limit": {"100"},
	}
	endpoint := "ws" + strings.TrimPrefix(provider.Origin, "http") + "/loki/api/v1/tail?" + params.Encode()
	source, _, err := websocket.Dial(ctx, endpoint, &websocket.DialOptions{HTTPClient: &http.Client{
		Transport:     provider.Transport,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}})
	if err != nil {
		return err
	}
	defer func() {
		if err := source.CloseNow(); err != nil {
			slog.DebugContext(ctx, "log stream was already closed")
		}
	}()
	source.SetReadLimit(8 << 20)
	if err := ready(); err != nil {
		return err
	}
	for {
		_, frame, err := source.Read(ctx)
		if err != nil {
			return err
		}
		var batch struct{ Streams []stream }
		if err := json.Unmarshal(frame, &batch); err != nil {
			return err
		}
		if err := receive(entries(batch.Streams)); err != nil {
			return err
		}
	}
}
