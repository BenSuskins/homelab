package loki

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/coder/websocket"
)

func Definition() addon.Definition {
	return addon.Definition{
		ID:        "loki",
		Views:     []addon.View{{Name: "logs", Tab: "health"}},
		Configure: addon.Service(operations),
	}
}

type client struct{ addon.Connection }

func operations(connection addon.Connection) []addon.Operation {
	provider := client{connection}
	return []addon.Operation{
		{Pattern: "GET /v1/addons/loki/logs", Audience: addon.Members, Handle: provider.logs},
		{Pattern: "GET /v1/addons/loki/live", Audience: addon.Members, Handle: provider.live},
	}
}

func selector(filters url.Values) string {
	var labels []string
	for _, name := range []string{"host", "container"} {
		if value := filters.Get(name); value != "" {
			labels = append(labels, name+"="+strconv.Quote(value))
		}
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
type entry struct {
	Timestamp float64           `json:"timestamp"`
	Labels    map[string]string `json:"labels"`
	Line      string            `json:"line"`
}

func entries(streams []stream) []entry {
	rows := []entry{}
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
			rows = append(rows, entry{float64(nanos) / 1e9, source.Labels, line})
		}
	}
	sort.SliceStable(
		rows,
		func(first, second int) bool { return rows[first].Timestamp < rows[second].Timestamp },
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
			slog.Error("Failed to close connection")
		}
	}()
	err = json.NewDecoder(io.LimitReader(response.Body, 16<<20)).Decode(&payload)
	if response.StatusCode != 200 || err != nil || payload.Status != "success" {
		return payload.Data, errors.New("log query failed")
	}
	return payload.Data, nil
}

func (provider client) logs(response http.ResponseWriter, request *http.Request) {
	filters := request.URL.Query()
	seconds, err := strconv.Atoi(filters.Get("seconds"))
	if err != nil || seconds <= 0 || seconds > 604800 {
		response.WriteHeader(400)
		return
	}
	now := time.Now()
	params := url.Values{
		"start": {strconv.FormatInt(now.Add(-time.Duration(seconds)*time.Second).UnixNano(), 10)},
		"end":   {strconv.FormatInt(now.UnixNano(), 10)},
	}
	params.Set("query", selector(filters))
	params.Set("limit", "500")
	params.Set("direction", "backward")
	ctx := request.Context()
	data, err := fetch[struct{ Result []stream }](ctx, provider, "query_range", params)
	if err != nil || data.Result == nil {
		response.WriteHeader(502)
		return
	}
	params.Del("query")
	params.Del("limit")
	params.Del("direction")
	hosts, err := fetch[[]string](ctx, provider, "label/host/values", params)
	if err != nil {
		slog.Warn("Loki host labels unavailable")
	}
	containers, err := fetch[[]string](ctx, provider, "label/container/values", params)
	if err != nil {
		slog.Warn("Loki container labels unavailable")
	}
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).
		Encode(map[string]any{"entries": entries(data.Result), "hosts": hosts, "containers": containers, "lastRefreshedAt": now.Unix()}); err != nil {
		slog.Error("Failed to write JSON response")
	}
}

func (provider client) live(response http.ResponseWriter, request *http.Request) {
	ctx, cancel := context.WithCancel(request.Context())
	defer cancel()
	params := url.Values{
		"query": {selector(request.URL.Query())},
		"start": {strconv.FormatInt(time.Now().UnixNano(), 10)},
		"limit": {"100"},
	}
	endpoint := "ws" + strings.TrimPrefix(provider.Origin, "http") + "/loki/api/v1/tail?" + params.Encode()
	transport := &http.Client{
		Transport:     provider.Transport,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	source, _, err := websocket.Dial(ctx, endpoint, &websocket.DialOptions{HTTPClient: transport})
	if err != nil {
		response.WriteHeader(502)
		return
	}
	defer func() {
		if err := source.CloseNow(); err != nil {
			slog.Error("Failed to close connection")
		}
	}()
	source.SetReadLimit(8 << 20)
	destination, err := websocket.Accept(response, request, nil)
	if err != nil {
		return
	}
	defer func() {
		if err := destination.CloseNow(); err != nil {
			slog.Error("Failed to close connection")
		}
	}()
	ctx = destination.CloseRead(ctx)
	for {
		_, frame, err := source.Read(ctx)
		if err != nil {
			return
		}
		var batch struct{ Streams []stream }
		if json.Unmarshal(frame, &batch) != nil {
			return
		}
		data, err := json.Marshal(entries(batch.Streams))
		if err != nil || destination.Write(ctx, websocket.MessageText, data) != nil {
			return
		}
	}
}
