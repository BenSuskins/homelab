package seerr

import (
	"context"
	"encoding/json"
	"net/http"
	"net/url"
	"strconv"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

type client struct{ addon.Connection }

type account struct {
	ID          int `json:"id"`
	Permissions int `json:"permissions"`
}

func (user account) managesRequests() bool { return user.Permissions&(2|16) != 0 }

var filters = map[string]string{
	"all":        "all",
	"issues":     "all",
	"pending":    "pending",
	"processing": "processing",
	"ready":      "available",
}

func requestQuery(filter, kind, scope string, user account) (url.Values, int) {
	query := url.Values{
		"take":          {"100"},
		"filter":        {filter},
		"mediaType":     {kind},
		"sort":          {"added"},
		"sortDirection": {"desc"},
	}
	switch scope {
	case "mine":
		query.Set("requestedBy", strconv.Itoa(user.ID))
	case "all":
		if !user.managesRequests() {
			return nil, http.StatusForbidden
		}
	default:
		return nil, http.StatusBadRequest
	}
	return query, 0
}

func requestRows(items []mediaRequest, status string) []mediaRequest {
	rows := make([]mediaRequest, 0, len(items))
	for _, item := range items {
		category := item.prepare()
		if status != "issues" || category == "issue" {
			rows = append(rows, item)
		}
	}
	return rows
}

type requestPage struct {
	rows []mediaRequest
	// total is nil when Seerr can't count what was asked for.
	total   *uint64
	next    uint64
	more    bool
	manages bool
}

func (session *session) requests(ctx context.Context, status, kind, scope string, offset uint64) (requestPage, error) {
	var user account
	if err := session.get(ctx, "auth/me", &user); err != nil {
		return requestPage{}, err
	}
	query, failure := requestQuery(filters[status], kind, scope, user)
	if failure != 0 {
		return requestPage{}, rejection{status: failure}
	}
	for {
		query.Set("skip", strconv.FormatUint(offset, 10))
		var page struct {
			Results  []mediaRequest
			PageInfo struct{ Results uint64 }
		}
		if err := session.get(ctx, "request?"+query.Encode(), &page); err != nil {
			return requestPage{}, err
		}
		rows := requestRows(page.Results, status)
		offset += uint64(len(page.Results))
		more := len(page.Results) > 0 && offset < page.PageInfo.Results
		if len(rows) == 0 && more {
			continue
		}
		result := requestPage{rows: rows, next: offset, more: more, manages: user.managesRequests()}
		// Seerr can't filter by issue, so its total would count every request.
		if status != "issues" {
			result.total = &page.PageInfo.Results
		}
		return result, nil
	}
}

type selection struct {
	Profile *int  `json:"profile"`
	Seasons []int `json:"seasons"`
}

type editableRequest struct {
	mediaRequest
	RootFolder        json.RawMessage
	LanguageProfileID json.RawMessage
	Tags              json.RawMessage
}

func (session *session) create(ctx context.Context, kind string, id int, input selection) (mediaRequest, error) {
	body := map[string]any{"mediaType": kind, "mediaId": id}
	if input.Profile != nil {
		body["profileId"] = input.Profile
	}
	if kind == "tv" {
		body["seasons"] = "all"
		if input.Seasons != nil && len(input.Seasons) == 0 {
			return mediaRequest{}, rejection{status: http.StatusBadRequest}
		}
		if input.Seasons != nil {
			body["seasons"] = input.Seasons
		}
	}
	var item mediaRequest
	if err := session.call(ctx, "POST", "request", body, &item); err != nil {
		return mediaRequest{}, err
	}
	item.prepare()
	return item, nil
}

func (session *session) edit(ctx context.Context, id int, input selection) (mediaRequest, error) {
	path := "request/" + strconv.Itoa(id)
	var current editableRequest
	if err := session.get(ctx, path, &current); err != nil {
		return mediaRequest{}, err
	}
	if current.Status != 1 {
		return mediaRequest{}, rejection{status: http.StatusConflict}
	}
	var viewer account
	if err := session.get(ctx, "auth/me", &viewer); err != nil {
		return mediaRequest{}, err
	}
	if !current.editable(viewer, current.kind()) {
		return mediaRequest{}, rejection{status: http.StatusForbidden}
	}
	if !viewer.advanced() {
		input.Profile = current.ProfileID
	}
	var updated mediaRequest
	if err := session.call(ctx, "PUT", path, editRequestBody(current, input), &updated); err != nil {
		return mediaRequest{}, err
	}
	updated.prepare()
	return updated, nil
}

func (item mediaRequest) kind() string {
	if item.Media != nil && item.Media.Type != "" {
		return item.Media.Type
	}
	return item.Type
}

func (session *session) remove(ctx context.Context, id int) error {
	path := "request/" + strconv.Itoa(id)
	var viewer account
	var item mediaRequest
	if err := session.get(ctx, "auth/me", &viewer); err != nil {
		return err
	}
	if err := session.get(ctx, path, &item); err != nil {
		return err
	}
	if !item.removable(viewer) {
		return rejection{status: http.StatusForbidden}
	}
	return session.call(ctx, "DELETE", path, nil, nil)
}

func editRequestBody(current editableRequest, input selection) map[string]any {
	body := map[string]any{"profileId": input.Profile}
	if current.ServerID != nil {
		body["serverId"] = *current.ServerID
	}
	for name, value := range map[string]json.RawMessage{
		"rootFolder": current.RootFolder, "languageProfileId": current.LanguageProfileID, "tags": current.Tags,
	} {
		if len(value) > 0 && string(value) != "null" {
			body[name] = value
		}
	}
	if input.Seasons != nil {
		body["seasons"] = input.Seasons
	}
	return body
}
