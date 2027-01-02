package gateway

import (
	"crypto/sha256"
	"crypto/subtle"
	"fmt"
	"log/slog"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/eventstore"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

const (
	eventsView     = "homelab.events"
	eventsPageSize = 30
)

type feedRow struct {
	ID     string          `json:"id"`
	Time   time.Time       `json:"time"`
	Symbol string          `json:"symbol"`
	Title  string          `json:"title"`
	Detail string          `json:"detail,omitempty"`
	Status addon.Component `json:"status"`
}

type feedPage struct {
	Events []feedRow `json:"events"`
	// Next fetches the following page. It is absent on the last one.
	Next string `json:"next,omitempty"`
}

func (server *server) feed(response http.ResponseWriter, request *http.Request) {
	cursor := eventstore.Newest
	if text := request.URL.Query().Get("before"); text != "" {
		parsed, err := eventstore.ParseCursor(text)
		if err != nil {
			response.WriteHeader(http.StatusBadRequest)
			return
		}
		cursor = parsed
	}
	// One extra row shows whether there is another page.
	rows, err := server.events.Before(request.Context(), cursor, eventsPageSize+1)
	if err != nil {
		slog.ErrorContext(request.Context(), "read events failed", "error", err)
		response.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	page := feedPage{Events: []feedRow{}}
	if len(rows) > eventsPageSize {
		rows = rows[:eventsPageSize]
		page.Next = rows[eventsPageSize-1].Cursor().String()
	}
	for _, row := range rows {
		page.Events = append(page.Events, feedRow{
			ID: strconv.FormatInt(row.ID, 10),
			// Swift's ISO 8601 decoder rejects fractional seconds.
			Time:   row.Changed.UTC().Truncate(time.Second),
			Symbol: row.Symbol,
			Title:  row.Title,
			Detail: row.Detail,
			Status: row.Status,
		})
	}
	respond(response, page)
}

// receive accepts messages from services on the home network, which have no
// Authelia session and prove themselves with the shared token instead.
func (server *server) receive(response http.ResponseWriter, request *http.Request) {
	if !server.trusts(request) {
		refuse(response, request, http.StatusUnauthorized, "events token is not valid")
		return
	}
	source := request.PathValue("addon")
	index := slices.IndexFunc(server.config.Addons, func(instance Instance) bool {
		return instance.ID == source && instance.definition.Events != nil
	})
	if index < 0 {
		response.WriteHeader(http.StatusNotFound)
		return
	}
	entries, err := read(server.config.Addons[index].definition.Events, request)
	if err != nil {
		slog.WarnContext(request.Context(), "event message rejected", "addon", source, "error", err)
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	if err := server.events.Record(request.Context(), source, time.Now(), entries); err != nil {
		slog.ErrorContext(request.Context(), "record events failed", "addon", source, "error", err)
		response.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	response.WriteHeader(http.StatusNoContent)
}

func (server *server) trusts(request *http.Request) bool {
	token, found := strings.CutPrefix(request.Header.Get("Authorization"), "Bearer ")
	if !found || server.config.EventsToken == "" {
		return false
	}
	given, expected := sha256.Sum256([]byte(token)), sha256.Sum256([]byte(server.config.EventsToken))
	return subtle.ConstantTimeCompare(given[:], expected[:]) == 1
}

func read(events *addon.Events, request *http.Request) ([]eventstore.Entry, error) {
	found, err := events.Read(request)
	if err != nil {
		return nil, err
	}
	entries := make([]eventstore.Entry, 0, len(found))
	for _, event := range found {
		index := slices.IndexFunc(events.Types, func(kind addon.EventType) bool { return kind.Name == event.Type })
		if index < 0 || event.Key == "" || event.Title == "" {
			return nil, fmt.Errorf("incomplete or unregistered event %q", event.Type)
		}
		entries = append(entries, eventstore.Entry{Event: event, Symbol: events.Types[index].Symbol})
	}
	return entries, nil
}
