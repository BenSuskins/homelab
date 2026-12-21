package seerr

import (
	"encoding/json"
	"net/http"
	"slices"
	"sort"
	"strconv"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
)

type season struct {
	Number   int    `json:"seasonNumber"`
	Name     string `json:"name,omitempty"`
	Episodes *int   `json:"episodeCount,omitempty"`
}
type profile struct {
	ID   int    `json:"id"`
	Name string `json:"name"`
}
type service struct {
	ID              int
	Is4K, IsDefault bool
	ActiveProfileID *int
}
type presentation struct {
	RequestProfile *int            `json:"requestProfile,omitempty"`
	Summary        string          `json:"summary"`
	Details        json.RawMessage `json:"details"`
	Current        *mediaRequest   `json:"current,omitempty"`
	Requested      []season        `json:"requested"`
	Remaining      []season        `json:"remaining"`
	EditSeasons    []int           `json:"editSeasons"`
	SeasonHeading  string          `json:"seasonHeading"`
	RequestLabel   string          `json:"requestLabel,omitempty"`
	More           bool            `json:"more"`
	Notice         string          `json:"notice,omitempty"`
	Quality        string          `json:"quality"`
	Profiles       []profile       `json:"profiles"`
	DefaultLabel   string          `json:"defaultLabel"`
	Edit           bool            `json:"edit"`
	DeleteRequest  bool            `json:"deleteRequest"`
	DeleteTitle    *int            `json:"deleteTitle,omitempty"`
	copies         []bool
}

func (item mediaRequest) ultra() bool { return item.Is4K != nil && *item.Is4K }
func (item mediaRequest) ownedBy(viewer account) bool {
	return viewer.ID > 0 && item.RequestedBy != nil && item.RequestedBy.ID == viewer.ID
}

func (item mediaRequest) removable(viewer account) bool {
	return viewer.managesRequests() || item.Status == 1 && item.ownedBy(viewer)
}

func (item mediaRequest) editable(viewer account, kind string) bool {
	return item.Status == 1 &&
		(viewer.managesRequests() || item.ownedBy(viewer) && (kind == "tv" || viewer.advanced()))
}
func (viewer account) advanced() bool {
	return viewer.managesRequests() || viewer.Permissions&8192 != 0
}

func (plan *presentation) seasons(kind string, available []season, items []mediaRequest, incomplete bool) {
	plan.SeasonHeading = "Requested seasons"
	if len(items) == 0 && !incomplete {
		plan.RequestLabel = "Request title"
	}
	if kind != "tv" {
		return
	}
	requested := map[int]bool{}
	all := false
	for _, item := range items {
		if item.Seasons == nil {
			all = true
		}
		for _, entry := range item.Seasons {
			requested[entry.Number] = true
		}
		if item.Media != nil &&
			((!item.ultra() && item.Media.Status == 4) || (item.ultra() && item.Media.Status4K == 4)) {
			plan.SeasonHeading = "Partly available · requested seasons"
		}
	}
	edit := map[int]bool{}
	if plan.Current != nil {
		for _, entry := range plan.Current.Seasons {
			edit[entry.Number] = true
		}
	}
	for _, entry := range available {
		if entry.Number > 0 {
			edit[entry.Number] = true
		}
		if requested[entry.Number] || (all && entry.Number > 0) {
			plan.Requested = append(plan.Requested, entry)
			delete(requested, entry.Number)
		} else if entry.Number > 0 && !incomplete {
			plan.Remaining = append(plan.Remaining, entry)
		}
	}
	for number := range requested {
		plan.Requested = append(plan.Requested, season{Number: number})
	}
	for number := range edit {
		plan.EditSeasons = append(plan.EditSeasons, number)
	}
	slices.Sort(plan.EditSeasons)
	sort.Slice(
		plan.Requested,
		func(left, right int) bool { return plan.Requested[left].Number < plan.Requested[right].Number },
	)
	switch {
	case incomplete:
		plan.Notice = "Seerr has a request for this series, but its season list could not be loaded."
	case len(items) > 0 && len(plan.Remaining) > 0:
		plan.RequestLabel = "Request more seasons"
		plan.More = true
		if plan.Current != nil {
			plan.RequestProfile = plan.Current.ProfileID
		}
	case len(items) > 0:
		plan.Notice = "All available seasons have already been requested."
	}
}

func (plan *presentation) actions(viewer account, record *title, kind string) {
	if record != nil && record.ID != nil && *record.ID > 0 && record.Status != 6 && viewer.managesRequests() {
		for _, ultra := range []bool{false, true} {
			status, external := record.Status, record.External
			if ultra {
				status, external = record.Status4K, record.External4K
			}
			if status != 7 && (external != nil || status >= 3 && status <= 5) {
				plan.copies = append(plan.copies, ultra)
			}
		}
		if len(plan.copies) == 0 || viewer.Permissions&2 != 0 {
			plan.DeleteTitle = record.ID
		}
	}
	if item := plan.Current; item != nil {
		plan.Edit = item.editable(viewer, kind)
		plan.DeleteRequest = plan.DeleteTitle == nil && item.removable(viewer)
	}
}

func (provider client) quality(
	response http.ResponseWriter,
	request *http.Request,
	plan *presentation,
	viewer account,
	record *title,
	kind string,
) {
	item := plan.Current
	plan.DefaultLabel = "Service default"
	plan.Quality = plan.DefaultLabel
	prefix := ""
	var explicit *int
	if item != nil {
		explicit = item.ServerID
		if item.ultra() {
			prefix = "4K · "
		}
		if item.ProfileID != nil {
			plan.Quality = "Profile #" + strconv.Itoa(*item.ProfileID)
		}
		plan.Quality = prefix + plan.Quality
	}
	needsProfiles := viewer.advanced() && (item == nil || plan.Edit)
	needsLookup := needsProfiles || item != nil && item.ProfileID != nil
	checkDefault := false
	if plan.DeleteTitle != nil {
		for _, ultra := range plan.copies {
			server := record.Service
			if ultra {
				server = record.Service4K
			}
			if server != nil && *server == 0 {
				checkDefault = true
			}
		}
	}
	if !needsLookup && !checkDefault {
		return
	}
	path := "service/radarr"
	if kind == "tv" {
		path = "service/sonarr"
	}
	var services []service
	if !provider.call(optionalResponse{response}, request, "GET", path, nil, &services) {
		if checkDefault {
			plan.DeleteTitle = nil
		}
		return
	}
	if checkDefault {
		for _, ultra := range plan.copies {
			server := record.Service
			if ultra {
				server = record.Service4K
			}
			if server != nil && *server == 0 &&
				!slices.ContainsFunc(
					services,
					func(entry service) bool { return entry.ID == 0 && entry.Is4K == ultra && entry.IsDefault },
				) {
				plan.DeleteTitle = nil
			}
		}
	}
	if !needsLookup {
		return
	}
	for _, entry := range services {
		if entry.Is4K != (item != nil && item.ultra()) {
			continue
		}
		if explicit != nil && *explicit >= 0 {
			if entry.ID != *explicit {
				continue
			}
		} else if !entry.IsDefault {
			continue
		}
		var settings struct{ Profiles []profile }
		if !provider.call(
			optionalResponse{response},
			request,
			"GET",
			path+"/"+strconv.Itoa(entry.ID),
			nil,
			&settings,
		) {
			return
		}
		for _, option := range settings.Profiles {
			if entry.ActiveProfileID != nil && option.ID == *entry.ActiveProfileID {
				plan.DefaultLabel = "Service default (" + option.Name + ")"
			}
			if item != nil && item.ProfileID != nil && option.ID == *item.ProfileID {
				plan.Quality = prefix + option.Name
			}
		}
		if needsProfiles && settings.Profiles != nil {
			plan.Profiles = settings.Profiles
		}
		return
	}
}

func (provider client) present(response http.ResponseWriter, request *http.Request) {
	kind := request.PathValue("kind")
	path := upstream.NumericPath(request, "{id}")
	if (kind != "tv" && kind != "movie") || path == "" {
		response.WriteHeader(400)
		return
	}
	var viewer account
	if !provider.call(response, request, "GET", "auth/me", nil, &viewer) {
		return
	}
	plan := presentation{
		Requested:   []season{},
		Remaining:   []season{},
		EditSeasons: []int{},
		Profiles:    []profile{},
	}
	if !provider.call(response, request, "GET", kind+"/"+path, nil, &plan.Details) {
		return
	}
	var detail titleDetails
	if json.Unmarshal(plan.Details, &detail) != nil || strconv.Itoa(detail.ID) != path {
		response.WriteHeader(502)
		return
	}
	plan.Summary = detail.summary(kind)
	record := detail.MediaInfo
	selected, err := strconv.Atoi(request.URL.Query().Get("selected"))
	if request.URL.Query().Has("selected") && (err != nil || selected < 1) {
		response.WriteHeader(400)
		return
	}
	ids := []int{}
	if selected > 0 {
		ids = append(ids, selected)
	}
	if record != nil {
		for _, summary := range record.Requests {
			if summary.ID > 0 && !slices.Contains(ids, summary.ID) {
				ids = append(ids, summary.ID)
			}
		}
	}
	var items []mediaRequest
	for _, id := range ids {
		var item mediaRequest
		if !provider.call(optionalResponse{response}, request, "GET", "request/"+strconv.Itoa(id), nil, &item) {
			continue
		}
		if item.ID != id || item.Media == nil || item.Media.TMDB == nil || *item.Media.TMDB != detail.ID {
			continue
		}
		actual := item.Media.Type
		if actual == "" {
			actual = item.Type
		}
		if actual != kind {
			continue
		}
		item.prepare()
		items = append(items, item)
	}
	sort.Slice(items, func(left, right int) bool {
		first, second := items[left], items[right]
		if first.ID == selected || second.ID == selected {
			return first.ID == selected && second.ID != selected
		}
		if first.ultra() != second.ultra() {
			return !first.ultra()
		}
		if first.Status != second.Status {
			return priority(first.Status) < priority(second.Status)
		}
		return first.ID < second.ID
	})
	if len(items) > 0 {
		plan.Current = &items[0]
	}
	if selected > 0 && (plan.Current == nil || plan.Current.ID != selected) {
		response.WriteHeader(409)
		return
	}
	plan.seasons(kind, detail.Seasons, items, len(ids) > len(items))
	plan.actions(viewer, record, kind)
	provider.quality(response, request, &plan, viewer, record, kind)
	if request.Method == "DELETE" {
		if plan.DeleteTitle == nil || strconv.Itoa(*plan.DeleteTitle) != request.URL.Query().Get("record") {
			response.WriteHeader(409)
			return
		}
		route := "media/" + strconv.Itoa(*plan.DeleteTitle)
		for _, ultra := range plan.copies {
			if !provider.call(
				response,
				request,
				"DELETE",
				route+"/file?is4k="+strconv.FormatBool(ultra),
				nil,
				nil,
			) {
				return
			}
		}
		if provider.call(response, request, "DELETE", route, nil, nil) {
			response.WriteHeader(204)
		}
		return
	}
	send(response, plan)
}
