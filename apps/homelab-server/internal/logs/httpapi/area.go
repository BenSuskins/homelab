// Package httpapi offers logs to the app. It decides the wording, the counts and the tones,
// so that the app only draws what it receives.
package httpapi

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/url"
	"slices"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/logs"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
	"github.com/coder/websocket"
)

// Area holds every log route.
func Area(products *logs.Products) *addon.Area {
	return &addon.Area{ID: "logs", Operations: []addon.Operation{
		{Pattern: "GET /v1/logs", Audience: addon.Members, Handle: handle(products, read)},
		{Pattern: "GET /v1/logs/live", Audience: addon.Members, Handle: handle(products, live)},
	}}
}

type handler func(source logs.Source, chosen selection, response http.ResponseWriter, request *http.Request)

func handle(products *logs.Products, next handler) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		source := products.Source()
		if source == nil {
			write(response, http.StatusNotFound, screen.Failure{Message: "This server does not offer logs."})
			return
		}
		chosen, valid := parse(request.URL.Query())
		if !valid {
			write(response, http.StatusBadRequest, screen.Failure{Message: "That filter is not available."})
			return
		}
		next(source, chosen, response, request)
	}
}

func parse(values url.Values) (selection, bool) {
	chosen := selection{
		window: values.Get(windowParameter),
		host:   values.Get(hostParameter), container: values.Get(containerParameter),
		filter: logs.Filter{Level: logs.Level(values.Get(levelParameter)), Search: values.Get(searchParameter)},
	}
	if chosen.window == "" {
		chosen.window = defaultWindow
	}
	valid := slices.ContainsFunc(windows, func(offered window) bool { return offered.value == chosen.window }) &&
		(chosen.filter.Level == "" || slices.Contains(logs.Levels, chosen.filter.Level))
	return chosen, valid
}

func read(source logs.Source, chosen selection, response http.ResponseWriter, request *http.Request) {
	snapshot, err := source.Read(request.Context(), chosen.query())
	if err != nil {
		write(response, http.StatusBadGateway, screen.Failure{Message: source.Name() + " is unavailable."})
		return
	}
	write(response, http.StatusOK, present(snapshot, chosen))
}

// live sends the whole list first and then every change to it.
func live(source logs.Source, chosen selection, response http.ResponseWriter, request *http.Request) {
	ctx, cancel := context.WithCancel(request.Context())
	defer cancel()
	var socket *websocket.Conn
	defer func() {
		if socket == nil {
			return
		}
		if err := socket.CloseNow(); err != nil {
			slog.DebugContext(ctx, "log viewer was already gone")
		}
	}()
	var buffer logs.Buffer
	send := func(added []logs.Line) error {
		data, err := json.Marshal(presentList(buffer.Lines, added, chosen))
		if err != nil {
			return err
		}
		return socket.Write(ctx, websocket.MessageText, data)
	}
	err := source.Follow(ctx, chosen.query(), func() error {
		snapshot, err := source.Read(ctx, chosen.query())
		if err != nil {
			return err
		}
		if socket, err = websocket.Accept(response, request, nil); err != nil {
			return err
		}
		// The app sends nothing, so this only notices when it leaves.
		go func() {
			defer cancel()
			<-socket.CloseRead(ctx).Done()
		}()
		return send(buffer.Add(snapshot.Entries))
	}, func(entries []logs.Entry) error { return send(buffer.Add(entries)) })
	if err != nil && socket == nil {
		write(response, http.StatusBadGateway, screen.Failure{Message: source.Name() + " is unavailable."})
	}
}

func write(response http.ResponseWriter, status int, value any) {
	response.Header().Set("Content-Type", "application/json")
	response.WriteHeader(status)
	if err := json.NewEncoder(response).Encode(value); err != nil {
		slog.Error("write log response failed")
	}
}

type window struct {
	value, short, spoken string
	length               time.Duration
}

const defaultWindow = "day"

var windows = []window{
	{"hour", "1h", "Last hour", time.Hour},
	{"sixHours", "6h", "Last 6 hours", 6 * time.Hour},
	{defaultWindow, "24h", "Last 24 hours", 24 * time.Hour},
	{"week", "7d", "Last 7 days", 7 * 24 * time.Hour},
}

// selection is what the person chose on the screen.
type selection struct {
	window, host, container string
	filter                  logs.Filter
}

func (s selection) query() logs.Query {
	query := logs.Query{Host: s.host, Container: s.container}
	for _, offered := range windows {
		if offered.value == s.window {
			query.Window = offered.length
		}
	}
	return query
}

func (s selection) active() bool { return s.host != "" || s.container != "" || s.filter.Active() }
