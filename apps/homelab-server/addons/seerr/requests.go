package seerr

import (
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"strconv"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

type client struct{ addon.Connection }

func requestRoutes(connection addon.Connection) []addon.Operation {
	provider := client{connection}
	return []addon.Operation{
		{Pattern: "GET /v1/addons/seerr/request", Audience: addon.Members, Handle: provider.page},
		{Pattern: "POST /v1/addons/seerr/request", Audience: addon.Members, Handle: provider.create},
		{Pattern: "PUT /v1/addons/seerr/request/{id}", Audience: addon.Members, Handle: provider.edit},
		{
			Pattern:  "DELETE /v1/addons/seerr/request/{id}",
			Audience: addon.Members,
			Handle:   provider.removeRequest,
		},
	}
}

func send(response http.ResponseWriter, value any) {
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).Encode(value); err != nil {
		slog.Warn("failed to write Seerr response")
	}
}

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

func (provider client) page(response http.ResponseWriter, request *http.Request) {
	session := provider.session(response, request)
	ctx := request.Context()
	input := request.URL.Query()
	filter, ok := filters[input.Get("status")]
	kind := input.Get("kind")
	offset, err := strconv.ParseUint(input.Get("offset"), 10, 32)
	if !ok || err != nil || kind != "all" && kind != "movie" && kind != "tv" {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	var user account
	if err := session.get(ctx, "auth/me", &user); err != nil {
		writeFailure(response, err)
		return
	}
	query, status := requestQuery(filter, kind, input.Get("scope"), user)
	if status != 0 {
		response.WriteHeader(status)
		return
	}
	for {
		query.Set("skip", strconv.FormatUint(offset, 10))
		var page struct {
			Results  []mediaRequest
			PageInfo struct{ Results uint64 }
		}
		if err := session.get(ctx, "request?"+query.Encode(), &page); err != nil {
			writeFailure(response, err)
			return
		}
		rows := requestRows(page.Results, input.Get("status"))
		offset += uint64(len(page.Results))
		more := len(page.Results) > 0 && offset < page.PageInfo.Results
		if len(rows) == 0 && more {
			continue
		}
		body := map[string]any{
			"summary": summarize(rows), "homeSummary": summarize(newestRows(rows, input.Get("summaryLimit"))),
			"viewer":     map[string]bool{"canManageRequests": user.managesRequests()},
			"results":    rows,
			"nextOffset": offset,
			"hasMore":    more,
		}
		// Seerr can't filter by issue, so its total would count every request.
		if input.Get("status") != "issues" {
			body["total"] = page.PageInfo.Results
		}
		send(response, body)
		return
	}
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

func newestRows(rows []mediaRequest, limit string) []mediaRequest {
	if count, err := strconv.Atoi(limit); err == nil && count > 0 && count < len(rows) {
		return rows[:count]
	}
	return rows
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

func decode(request *http.Request, value any) bool {
	decoder := json.NewDecoder(request.Body)
	decoder.DisallowUnknownFields()
	return decoder.Decode(value) == nil && decoder.Decode(new(any)) == io.EOF
}

func (provider client) create(response http.ResponseWriter, request *http.Request) {
	session := provider.session(response, request)
	ctx := request.Context()
	var input struct {
		selection
		Kind string `json:"kind"`
		ID   int    `json:"id"`
	}
	if !decode(request, &input) || input.ID <= 0 || input.Kind != "movie" && input.Kind != "tv" {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	body := map[string]any{"mediaType": input.Kind, "mediaId": input.ID}
	if input.Profile != nil {
		body["profileId"] = input.Profile
	}
	if input.Kind == "tv" {
		body["seasons"] = "all"
		if input.Seasons != nil && len(input.Seasons) == 0 {
			response.WriteHeader(http.StatusBadRequest)
			return
		}
		if input.Seasons != nil {
			body["seasons"] = input.Seasons
		}
	}
	var item mediaRequest
	if err := session.call(ctx, "POST", "request", body, &item); err != nil {
		writeFailure(response, err)
		return
	}

	item.prepare()
	send(response, item)
}

func (provider client) edit(response http.ResponseWriter, request *http.Request) {
	session := provider.session(response, request)
	ctx := request.Context()
	var input selection
	path := upstream.NumericPath(request, "request/{id}")
	if path == "" || !decode(request, &input) {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	var current editableRequest
	if err := session.get(ctx, path, &current); err != nil {
		writeFailure(response, err)
		return
	}
	if current.Status != 1 {
		response.WriteHeader(http.StatusConflict)
		return
	}
	var viewer account
	if err := session.get(ctx, "auth/me", &viewer); err != nil {
		writeFailure(response, err)
		return
	}
	kind := current.Type
	if current.Media != nil && current.Media.Type != "" {
		kind = current.Media.Type
	}
	if !current.editable(viewer, kind) {
		response.WriteHeader(http.StatusForbidden)
		return
	}
	if !viewer.advanced() {
		input.Profile = current.ProfileID
	}
	body := editRequestBody(current, input)
	var updated mediaRequest
	if err := session.call(ctx, "PUT", path, body, &updated); err != nil {
		writeFailure(response, err)
		return
	}

	updated.prepare()
	send(response, updated)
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

func (provider client) removeRequest(response http.ResponseWriter, request *http.Request) {
	session := provider.session(response, request)
	ctx := request.Context()
	path := upstream.NumericPath(request, "request/{id}")
	if path == "" {
		response.WriteHeader(400)
		return
	}
	var viewer account
	var item mediaRequest
	if err := session.get(ctx, "auth/me", &viewer); err != nil {
		writeFailure(response, err)
		return
	}
	if err := session.get(ctx, path, &item); err != nil {
		writeFailure(response, err)
		return
	}
	if !item.removable(viewer) {
		response.WriteHeader(http.StatusForbidden)
		return
	}
	if err := session.call(ctx, "DELETE", path, nil, nil); err != nil {
		writeFailure(response, err)
		return
	}

	response.WriteHeader(http.StatusNoContent)
}
