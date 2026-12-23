package seerr

import (
	"context"
	"errors"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

type datedRequest struct {
	mediaRequest
	CreatedAt time.Time
}

// activity lists the signed-in person's own requests, even when their account
// can manage everyone's.
func activity(request addon.ActivityRequest) ([]addon.Activity, error) {
	if request.Incoming.Header.Get("X-Homelab-Media") == "" {
		// Not linking Seerr is a choice, not a failure.
		return nil, nil
	}
	ctx := request.Incoming.Context()
	session := client{request.Connection}.linkedSession(request.Incoming, request.Headers)
	var viewer account
	if err := session.get(ctx, "auth/me", &viewer); err != nil {
		return nil, err
	}
	if viewer.ID <= 0 {
		return nil, errors.New("no viewer in Seerr session")
	}
	query := url.Values{
		"take":          {strconv.Itoa(request.Limit)},
		"skip":          {"0"},
		"filter":        {"all"},
		"mediaType":     {"all"},
		"sort":          {"added"},
		"sortDirection": {"desc"},
		"requestedBy":   {strconv.Itoa(viewer.ID)},
	}
	var page struct{ Results []datedRequest }
	if err := session.get(ctx, "request?"+query.Encode(), &page); err != nil {
		return nil, err
	}
	items := slices.DeleteFunc(page.Results, func(item datedRequest) bool {
		return item.CreatedAt.IsZero() || item.RequestedBy != nil && item.RequestedBy.ID != viewer.ID
	})
	entries := make([]addon.Activity, len(items))
	var lookups sync.WaitGroup
	for index := range items {
		item := &items[index]
		item.prepare()
		lookups.Go(func() {
			entries[index] = addon.Activity{
				ID:     strconv.Itoa(item.ID),
				Time:   item.CreatedAt,
				Title:  session.requestTitle(ctx, item.mediaRequest),
				Detail: item.description(),
				Status: *item.Cover,
			}
		})
	}
	lookups.Wait()
	return entries, nil
}

func (item mediaRequest) kind() string {
	if item.Media != nil && item.Media.Type != "" {
		return item.Media.Type
	}
	return item.Type
}

func (item mediaRequest) description() string {
	parts := []string{"Movie"}
	if item.kind() == "tv" {
		parts[0] = "TV series"
	}
	if item.ultra() {
		parts = append(parts, "4K")
	}
	return strings.Join(parts, " · ")
}

// Seerr lists requests without their titles. A request whose title can't be
// read still belongs in the feed.
func (session *session) requestTitle(ctx context.Context, item mediaRequest) string {
	const unknown = "Media request"
	kind := item.kind()
	if item.Media == nil || item.Media.TMDB == nil || kind != "movie" && kind != "tv" {
		return unknown
	}
	// Lookups run side by side, so none of them may replace the shared session.
	lookup := *session
	lookup.rotate = func(string) {}
	var detail struct{ Title, Name string }
	if lookup.get(ctx, kind+"/"+strconv.Itoa(*item.Media.TMDB), &detail) != nil {
		return unknown
	}
	if name := recommendationTitle(detail.Title, detail.Name); name != "" {
		return name
	}
	return unknown
}
