package httpapi

import (
	"context"
	"log/slog"
	"net/http"
	"strconv"
	"sync"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// activityPage heads the media tab with what is going on now.
type activityPage struct {
	Rows []activityRow `json:"rows"`
}

// activityRow leads to the screen for View, which the layout may leave out.
type activityRow struct {
	View   string `json:"view"`
	Title  string `json:"title"`
	Symbol string `json:"symbol"`
	Tone   string `json:"tone"`
	// Detail is empty when there is nothing to report, or when it can't be read.
	Detail string `json:"detail,omitempty"`
}

// activity is one person's call. Each row reads its own product, and one that is slow or
// unavailable only costs its detail.
type activity struct {
	products *media.Products
	session  *media.Session
}

func activityRoute(products *media.Products) addon.Operation {
	return addon.Operation{
		Pattern: "GET /v1/media/activity", Audience: addon.Members,
		Handle: func(response http.ResponseWriter, request *http.Request) {
			ctx, cancel := context.WithTimeout(request.Context(), extrasTimeout)
			defer cancel()
			reader := activity{products, &media.Session{Token: request.Header.Get(sessionHeader)}}
			page := reader.page(ctx)
			if reader.session.Token != "" {
				response.Header().Set(sessionHeader, reader.session.Token)
			}
			write(response, http.StatusOK, page)
		},
	}
}

func (a activity) page(ctx context.Context) activityPage {
	var downloads, requests activityRow
	var reads sync.WaitGroup
	page := activityPage{Rows: []activityRow{}}
	if client := a.products.Downloads(); client != nil {
		reads.Go(func() { downloads = a.downloads(ctx, client) })
	}
	if catalogue := a.products.Catalogue(); catalogue != nil && a.session.Token != "" {
		reads.Go(func() { requests = a.requests(ctx, catalogue) })
	}
	reads.Wait()
	for _, row := range []activityRow{downloads, requests} {
		if row.View != "" {
			page.Rows = append(page.Rows, row)
		}
	}
	return page
}

func (a activity) downloads(ctx context.Context, client *media.Downloads) activityRow {
	row := activityRow{View: "media.downloads", Title: "Downloads", Symbol: "arrow.down.circle", Tone: "accent"}
	if stuck := stuckDownloads(ctx, a.products); stuck != nil && len(stuck.Rows) > 0 {
		row.Symbol, row.Tone, row.Detail = attentionSymbol, "warning", needsAttention(len(stuck.Rows))
		return row
	}
	items, err := client.List(ctx)
	if err != nil {
		slog.WarnContext(ctx, "downloads for media activity unavailable")
		return row
	}
	active := 0
	for _, item := range items {
		if item.Progress < 1 {
			active++
		}
	}
	if active > 0 {
		row.Detail = strconv.Itoa(active) + " active"
	}
	return row
}

func (a activity) requests(ctx context.Context, catalogue media.Catalogue) activityRow {
	row := activityRow{View: "media.requests", Title: "Requests", Symbol: "list.bullet", Tone: "requests"}
	page, err := catalogue.Requests(ctx, a.session, media.RequestQuery{Status: media.AnyStatus})
	if err != nil {
		slog.WarnContext(ctx, "requests for media activity unavailable")
		return row
	}
	waiting := 0
	for _, request := range page.Requests {
		if request.Status == media.Pending || request.Status == media.Processing {
			waiting++
		}
	}
	if waiting > 0 {
		row.Detail = strconv.Itoa(waiting)
		if page.More {
			row.Detail += "+"
		}
		row.Detail += " on the way"
	}
	return row
}

const attentionSymbol = "exclamationmark.triangle.fill"

func needsAttention(count int) string {
	if count == 1 {
		return "1 needs attention"
	}
	return strconv.Itoa(count) + " need attention"
}
