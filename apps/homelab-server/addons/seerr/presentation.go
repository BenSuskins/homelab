package seerr

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"slices"
	"sort"
	"strconv"
	"sync"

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
	requested, all, partlyAvailable := requestedSeasons(items)
	if partlyAvailable {
		plan.SeasonHeading = "Partly available · requested seasons"
	}
	edit := map[int]bool{}
	if plan.Current != nil {
		for _, entry := range plan.Current.Seasons {
			edit[entry.Number] = true
		}
	}
	plan.partitionSeasons(available, requested, edit, all, incomplete)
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

func requestedSeasons(items []mediaRequest) (map[int]bool, bool, bool) {
	requested := map[int]bool{}
	all, partlyAvailable := false, false
	for _, item := range items {
		if item.Seasons == nil {
			all = true
		}
		for _, entry := range item.Seasons {
			requested[entry.Number] = true
		}
		if item.Media != nil &&
			((!item.ultra() && item.Media.Status == 4) || (item.ultra() && item.Media.Status4K == 4)) {
			partlyAvailable = true
		}
	}
	return requested, all, partlyAvailable
}

func (plan *presentation) partitionSeasons(available []season, requested, edit map[int]bool, all, incomplete bool) {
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
}

// Both reads and deletes use a fresh title and the caller's current permissions.
type loadedTitle struct {
	kind        string
	viewer      account
	detail      titleDetails
	raw         json.RawMessage
	servicePath string
	services    func() []service
}

func (loaded loadedTitle) deletion() (*int, []bool) {
	record, viewer := loaded.detail.MediaInfo, loaded.viewer
	var copies []bool
	if record == nil || record.ID == nil || *record.ID <= 0 || record.Status == 6 || !viewer.managesRequests() {
		return nil, nil
	}
	copies = deletableCopies(record)
	if len(copies) > 0 && viewer.Permissions&2 == 0 {
		return nil, nil
	}
	for _, ultra := range copies {
		server := record.Service
		if ultra {
			server = record.Service4K
		}
		if server != nil && *server == 0 && !slices.ContainsFunc(loaded.services(), func(entry service) bool {
			return entry.ID == 0 && entry.Is4K == ultra && entry.IsDefault
		}) {
			return nil, nil
		}
	}
	return record.ID, copies
}

func deletableCopies(record *title) []bool {
	var copies []bool
	for _, ultra := range []bool{false, true} {
		status, external := record.Status, record.External
		if ultra {
			status, external = record.Status4K, record.External4K
		}
		if status != 7 && (external != nil || status >= 3 && status <= 5) {
			copies = append(copies, ultra)
		}
	}
	return copies
}

func (session *session) quality(ctx context.Context, plan *presentation, loaded loadedTitle) {
	viewer := loaded.viewer
	item := plan.Current
	plan.DefaultLabel = "Service default"
	plan.Quality = plan.DefaultLabel
	prefix, explicit := plan.initialQuality(item)
	needsProfiles := viewer.advanced() && (item == nil || plan.Edit)
	needsLookup := needsProfiles || hasProfile(item)
	if !needsLookup {
		return
	}
	for _, entry := range loaded.services() {
		if entry.Is4K != (item != nil && item.ultra()) {
			continue
		}
		if !matchesService(entry, explicit) {
			continue
		}
		var settings struct{ Profiles []profile }
		if session.get(ctx, loaded.servicePath+"/"+strconv.Itoa(entry.ID), &settings) != nil {
			return
		}
		plan.describeProfiles(entry, item, settings.Profiles, prefix)
		if needsProfiles && settings.Profiles != nil {
			plan.Profiles = settings.Profiles
		}
		return
	}
}

func hasProfile(item *mediaRequest) bool {
	return item != nil && item.ProfileID != nil
}

func (plan *presentation) initialQuality(item *mediaRequest) (string, *int) {
	if item == nil {
		return "", nil
	}
	prefix := ""
	if item.ultra() {
		prefix = "4K · "
	}
	if item.ProfileID != nil {
		plan.Quality = "Profile #" + strconv.Itoa(*item.ProfileID)
	}
	plan.Quality = prefix + plan.Quality
	return prefix, item.ServerID
}

func (plan *presentation) describeProfiles(entry service, item *mediaRequest, profiles []profile, prefix string) {
	for _, option := range profiles {
		if entry.ActiveProfileID != nil && option.ID == *entry.ActiveProfileID {
			plan.DefaultLabel = "Service default (" + option.Name + ")"
		}
		if item != nil && item.ProfileID != nil && option.ID == *item.ProfileID {
			plan.Quality = prefix + option.Name
		}
	}
}

func matchesService(entry service, explicit *int) bool {
	if explicit != nil && *explicit >= 0 {
		return entry.ID == *explicit
	}
	return entry.IsDefault
}

func (session *session) loadTitle(request *http.Request) (loadedTitle, error) {
	var loaded loadedTitle
	ctx := request.Context()
	kind := request.PathValue("kind")
	path := upstream.NumericPath(request, "{id}")
	if (kind != "tv" && kind != "movie") || path == "" {
		return loaded, rejection{status: http.StatusBadRequest}
	}
	loaded.kind = kind
	if err := session.get(ctx, "auth/me", &loaded.viewer); err != nil {
		return loaded, err
	}
	if err := session.get(ctx, kind+"/"+path, &loaded.raw); err != nil {
		return loaded, err
	}
	if json.Unmarshal(loaded.raw, &loaded.detail) != nil || strconv.Itoa(loaded.detail.ID) != path {
		return loaded, errors.New("unexpected title")
	}
	servicePath := "service/radarr"
	if kind == "tv" {
		servicePath = "service/sonarr"
	}
	loaded.servicePath = servicePath
	loaded.services = sync.OnceValue(func() []service {
		var entries []service
		if session.get(ctx, servicePath, &entries) != nil {
			return nil
		}
		return entries
	})
	return loaded, nil
}

func (provider client) present(response http.ResponseWriter, request *http.Request) {
	session := provider.session(response, request)
	loaded, err := session.loadTitle(request)
	if err != nil {
		writeFailure(response, err)
		return
	}
	ctx := request.Context()
	viewer, detail, kind := loaded.viewer, loaded.detail, loaded.kind
	plan := presentation{
		Details:     loaded.raw,
		Requested:   []season{},
		Remaining:   []season{},
		EditSeasons: []int{},
		Profiles:    []profile{},
	}
	plan.DeleteTitle, _ = loaded.deletion()
	plan.Summary = detail.summary(kind)
	record := detail.MediaInfo
	selected, err := strconv.Atoi(request.URL.Query().Get("selected"))
	if request.URL.Query().Has("selected") && (err != nil || selected < 1) {
		response.WriteHeader(400)
		return
	}
	ids := titleRequestIDs(record, selected)
	items := session.titleRequests(ctx, ids, detail.ID, kind)
	sortTitleRequests(items, selected)
	if len(items) > 0 {
		plan.Current = &items[0]
	}
	if selected > 0 && (plan.Current == nil || plan.Current.ID != selected) {
		response.WriteHeader(409)
		return
	}
	plan.seasons(kind, detail.Seasons, items, len(ids) > len(items))
	if item := plan.Current; item != nil {
		plan.Edit = item.editable(viewer, kind)
		plan.DeleteRequest = plan.DeleteTitle == nil && item.removable(viewer)
	}
	session.quality(ctx, &plan, loaded)
	send(response, plan)
}

func titleRequestIDs(record *title, selected int) []int {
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
	return ids
}

func sortTitleRequests(items []mediaRequest, selected int) {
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
}

func (session *session) titleRequests(ctx context.Context, ids []int, titleID int, kind string) []mediaRequest {
	var items []mediaRequest
	for _, id := range ids {
		var item mediaRequest
		if session.get(ctx, "request/"+strconv.Itoa(id), &item) != nil {
			continue
		}
		if item.ID != id || item.Media == nil || item.Media.TMDB == nil || *item.Media.TMDB != titleID {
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
	return items
}

func (provider client) deleteTitle(response http.ResponseWriter, request *http.Request) {
	session := provider.session(response, request)
	loaded, err := session.loadTitle(request)
	if err != nil {
		writeFailure(response, err)
		return
	}
	id, copies := loaded.deletion()
	if id == nil || strconv.Itoa(*id) != request.URL.Query().Get("record") {
		response.WriteHeader(http.StatusConflict)
		return
	}
	route := "media/" + strconv.Itoa(*id)
	for _, ultra := range copies {
		if err := session.call(request.Context(), "DELETE", route+"/file?is4k="+strconv.FormatBool(ultra), nil, nil); err != nil {
			writeFailure(response, err)
			return
		}
	}
	if err := session.call(request.Context(), "DELETE", route, nil, nil); err != nil {
		writeFailure(response, err)
		return
	}
	response.WriteHeader(http.StatusNoContent)
}
