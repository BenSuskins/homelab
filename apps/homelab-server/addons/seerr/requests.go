package seerr

import (
	"bytes"
	"encoding/json"
	"io"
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
		{Pattern: "GET /v1/addons/seerr/auth/me", Audience: addon.Members, Handle: provider.viewer},
		{Pattern: "GET /v1/addons/seerr/request", Audience: addon.Members, Handle: provider.page},
		{Pattern: "GET /v1/addons/seerr/request/{id}", Audience: addon.Members, Handle: provider.detail},
		{Pattern: "POST /v1/addons/seerr/request", Audience: addon.Members, Handle: provider.create},
		{Pattern: "PUT /v1/addons/seerr/request/{id}", Audience: addon.Members, Handle: provider.edit},
		{
			Pattern:  "DELETE /v1/addons/seerr/request/{id}",
			Audience: addon.Members,
			Handle:   provider.removeRequest,
		},
	}
}

// Preserve the signed-in person's session across a multi-step operation.
func (provider client) call(
	response http.ResponseWriter,
	request *http.Request,
	method, route string,
	body any,
	target any,
) bool {
	var data []byte
	var err error
	if body != nil {
		data, err = json.Marshal(body)
		if err != nil {
			response.WriteHeader(http.StatusBadRequest)
			return false
		}
	}
	outbound, err := http.NewRequestWithContext(
		request.Context(),
		method,
		provider.Origin+"/api/v1/"+route,
		bytes.NewReader(data),
	)
	if err != nil {
		response.WriteHeader(http.StatusBadRequest)
		return false
	}
	outbound.Header.Set("Cookie", mediaCookie(request))
	outbound.Header.Set("Accept", "application/json")
	outbound.Header.Set("Content-Type", "application/json")
	result, err := provider.Transport.RoundTrip(outbound)
	if err != nil {
		response.WriteHeader(http.StatusBadGateway)
		return false
	}
	defer result.Body.Close()
	sessionCookie(result, response.Header())
	for _, cookie := range result.Cookies() {
		if cookie.Name == "connect.sid" {
			request.Header.Set("X-Homelab-Media", cookie.Value)
		}
	}
	if result.StatusCode >= 400 {
		response.WriteHeader(result.StatusCode)
		io.Copy(response, io.LimitReader(result.Body, 1<<16))
		return false
	}
	if result.StatusCode < 200 || result.StatusCode >= 300 || target != nil &&
		json.NewDecoder(io.LimitReader(result.Body, 16<<20)).Decode(target) != nil {
		response.WriteHeader(http.StatusBadGateway)
		return false
	}
	return true
}

func send(response http.ResponseWriter, value any) {
	response.Header().Set("Content-Type", "application/json")
	json.NewEncoder(response).Encode(value)
}

type account struct {
	ID          int `json:"id"`
	Permissions int `json:"permissions"`
}

func (user account) managesRequests() bool { return user.Permissions&(2|16) != 0 }

func (provider client) viewer(response http.ResponseWriter, request *http.Request) {
	var user account
	if !provider.call(response, request, "GET", "auth/me", nil, &user) {
		return
	}
	send(response, user.capabilities())
}

func (user account) capabilities() map[string]any {
	return map[string]any{
		"id": user.ID, "canDeleteMediaFiles": user.Permissions&2 != 0,
		"canManageRequests":  user.managesRequests(),
		"canRequestAdvanced": user.advanced(),
	}
}

var filters = map[string]string{
	"all":        "all",
	"issues":     "all",
	"pending":    "pending",
	"processing": "processing",
	"ready":      "available",
}

func (provider client) page(response http.ResponseWriter, request *http.Request) {
	input := request.URL.Query()
	filter, ok := filters[input.Get("status")]
	kind := input.Get("kind")
	offset, err := strconv.ParseUint(input.Get("offset"), 10, 32)
	if !ok || err != nil || kind != "all" && kind != "movie" && kind != "tv" {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	var user account
	if !provider.call(response, request, "GET", "auth/me", nil, &user) {
		return
	}
	query := url.Values{
		"take":          {"100"},
		"filter":        {filter},
		"mediaType":     {kind},
		"sort":          {"added"},
		"sortDirection": {"desc"},
	}
	switch input.Get("scope") {
	case "mine":
		query.Set("requestedBy", strconv.Itoa(user.ID))
	case "all":
		if !user.managesRequests() {
			response.WriteHeader(http.StatusForbidden)
			return
		}
	default:
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	for {
		query.Set("skip", strconv.FormatUint(offset, 10))
		var page struct {
			Results  []mediaRequest
			PageInfo struct{ Results uint64 }
		}
		if !provider.call(response, request, "GET", "request?"+query.Encode(), nil, &page) {
			return
		}
		rows := make([]mediaRequest, 0, len(page.Results))
		for _, item := range page.Results {
			category := item.prepare()
			if input.Get("status") != "issues" || category == "issue" {
				rows = append(rows, item)
			}
		}
		offset += uint64(len(page.Results))
		more := len(page.Results) > 0 && offset < page.PageInfo.Results
		if len(rows) == 0 && more {
			continue
		}
		recent := rows
		if limit, err := strconv.Atoi(input.Get("summaryLimit")); err == nil && limit > 0 && limit < len(rows) {
			recent = rows[:limit]
		}
		send(
			response,
			map[string]any{
				"summary": summarize(rows), "homeSummary": summarize(recent),
				"viewer":     user.capabilities(),
				"results":    rows,
				"nextOffset": offset,
				"hasMore":    more,
			},
		)
		return
	}
}

func (provider client) detail(response http.ResponseWriter, request *http.Request) {
	path := upstream.NumericPath(request, "request/{id}")
	if path == "" {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	var item mediaRequest
	if provider.call(response, request, "GET", path, nil, &item) {
		item.prepare()
		send(response, item)
	}
}

type selection struct {
	Profile *int  `json:"profile"`
	Seasons []int `json:"seasons"`
}

func decode(request *http.Request, value any) bool {
	decoder := json.NewDecoder(request.Body)
	decoder.DisallowUnknownFields()
	return decoder.Decode(value) == nil && decoder.Decode(new(any)) == io.EOF
}

func (provider client) create(response http.ResponseWriter, request *http.Request) {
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
		if input.Seasons != nil {
			if len(input.Seasons) == 0 {
				response.WriteHeader(http.StatusBadRequest)
				return
			}
			body["seasons"] = input.Seasons
		}
	}
	var item mediaRequest
	if provider.call(response, request, "POST", "request", body, &item) {
		item.prepare()
		send(response, item)
	}
}

func (provider client) edit(response http.ResponseWriter, request *http.Request) {
	var input selection
	path := upstream.NumericPath(request, "request/{id}")
	if path == "" || !decode(request, &input) {
		response.WriteHeader(http.StatusBadRequest)
		return
	}
	var current struct {
		mediaRequest
		RootFolder        json.RawMessage
		LanguageProfileID json.RawMessage
		Tags              json.RawMessage
	}
	if !provider.call(response, request, "GET", path, nil, &current) {
		return
	}
	if current.Status != 1 {
		response.WriteHeader(http.StatusConflict)
		return
	}
	var viewer account
	if !provider.call(response, request, "GET", "auth/me", nil, &viewer) {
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
	var updated mediaRequest
	if provider.call(response, request, "PUT", path, body, &updated) {
		updated.prepare()
		send(response, updated)
	}
}

func (provider client) removeRequest(response http.ResponseWriter, request *http.Request) {
	path := upstream.NumericPath(request, "request/{id}")
	if path == "" {
		response.WriteHeader(400)
		return
	}
	var viewer account
	var item mediaRequest
	if !provider.call(response, request, "GET", "auth/me", nil, &viewer) ||
		!provider.call(response, request, "GET", path, nil, &item) {
		return
	}
	if !item.removable(viewer) {
		response.WriteHeader(http.StatusForbidden)
		return
	}
	if provider.call(response, request, "DELETE", path, nil, nil) {
		response.WriteHeader(http.StatusNoContent)
	}
}
