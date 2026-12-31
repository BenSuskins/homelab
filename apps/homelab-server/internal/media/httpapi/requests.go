package httpapi

import (
	"net/url"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

type requestsPage struct {
	Title   string          `json:"title"`
	Summary requestsSummary `json:"summary"`
	Filters []screen.Filter `json:"filters"`
	// Filtered means that at least one filter leaves something out.
	Filtered bool             `json:"filtered"`
	Sections []requestSection `json:"sections"`
	Next     string           `json:"next,omitempty"`
	Empty    screen.Empty     `json:"empty"`
}

// requestSection continues on the next page, at the same place in the list.
type requestSection struct {
	Heading  string        `json:"heading"`
	Requests []requestCard `json:"requests"`
}

type requestsSummary struct {
	Count string `json:"count"`
	// Headline fits on one line. It is the status that matters most.
	Headline string `json:"headline"`
	Detail   string `json:"detail"`
	Empty    bool   `json:"empty"`
}

type requestCard struct {
	ID     int    `json:"id"`
	Title  string `json:"title"`
	Detail string `json:"detail,omitempty"`
	// Tone is empty for ordinary text.
	Tone   string         `json:"tone,omitempty"`
	Status *requestStatus `json:"status,omitempty"`
	// Path opens the title's page, and Card loads its name and poster. Both are missing for
	// a request whose title is unknown.
	Path string `json:"path,omitempty"`
	Card string `json:"card,omitempty"`
}

func requestPath(id int) string { return "media/requests/" + strconv.Itoa(id) }

func (v visit) requests() (any, error) {
	input := v.URL.Query()
	query := media.RequestQuery{
		Everyone: input.Get("scope") == "all", Kind: media.Kind(input.Get("kind")), Status: media.AnyStatus,
	}
	if query.Kind == "all" {
		query.Kind = ""
	}
	if status := input.Get("status"); status != "" {
		query.Status = media.RequestStatus(status)
	}
	if query.Kind != "" && query.Kind != media.Movie && query.Kind != media.Series {
		return nil, media.ErrInvalid
	}
	if offset := input.Get("offset"); offset != "" {
		value, err := strconv.ParseUint(offset, 10, 32)
		if err != nil {
			return nil, media.ErrInvalid
		}
		query.Offset = value
	}
	page, err := v.Requests(v.Context(), v.session, query)
	if err != nil {
		return nil, err
	}
	return presentRequests(query, page), nil
}

func presentRequests(query media.RequestQuery, page media.RequestPage) requestsPage {
	result := requestsPage{
		Title: "Requests", Summary: summarize(page), Filters: requestFilters(query, page.SeesEveryone),
		Filtered: query.Everyone || query.Kind != "" || query.Status != media.AnyStatus,
		Sections: requestSections(page.Requests, time.Now()),
		Empty: screen.Empty{
			Title: "No requests yet", Message: "Titles you request will appear here.", Symbol: "tray",
		},
	}
	if query.Kind != "" || query.Status != media.AnyStatus {
		result.Empty.Title, result.Empty.Message = "No matching requests", "Try a different status or media type."
	}
	if page.More {
		values := url.Values{"offset": {strconv.FormatUint(page.Next, 10)}}
		for _, filter := range result.Filters {
			values.Set(filter.Name, filter.Selected)
		}
		result.Next = "media/requests?" + values.Encode()
	}
	return result
}

// requestSections puts what needs somebody first. Every page has the same sections, some of them empty.
func requestSections(requests []media.Request, now time.Time) []requestSection {
	sections := []requestSection{
		{"Needs attention", []requestCard{}}, {"On the way", []requestCard{}}, {"Ready", []requestCard{}},
	}
	for _, request := range requests {
		index := 1
		switch request.Status {
		case media.Issues:
			index = 0
		case media.Ready:
			index = 2
		case media.AnyStatus, media.Pending, media.Processing:
		}
		sections[index].Requests = append(sections[index].Requests, presentRequest(request, now))
	}
	return sections
}

func presentRequest(request media.Request, now time.Time) requestCard {
	card := requestCard{ID: request.ID, Title: request.Name, Status: presentStatus(request)}
	var parts []string
	if request.UltraHD {
		parts = append(parts, "4K")
	}
	if seasons := seasonNumbers(request.Seasons); seasons != "" {
		parts = append(parts, seasons)
	}
	state, tone := requestState(request, now)
	if state != "" {
		parts = append(parts, state)
	}
	card.Detail, card.Tone = strings.Join(parts, " · "), tone
	if card.Title == "" {
		card.Title = "Media request"
	}
	if request.Title.ID > 0 && request.Title.Kind != "" {
		path := titlePath(request.Title)
		card.Path, card.Card = path+"?request="+strconv.Itoa(request.ID), path+"/card"
	}
	return card
}

// requestState says what a request is waiting for, and in which tone.
func requestState(request media.Request, now time.Time) (state, tone string) {
	switch {
	case request.Status == media.Ready && request.Added.IsZero():
		return "", ""
	case request.Status == media.Ready:
		return "Added " + shortDate(request.Added, now), ""
	case request.Status == media.Issues && request.Cover != nil:
		return request.Cover.Label, "negative"
	case request.Status == media.Pending:
		return "Waiting for approval", "warning"
	case request.Transfer == nil:
		return "Waiting for a release", "warning"
	case request.Transfer.Remaining > 0:
		return timeLeft(request.Transfer.Remaining), ""
	default:
		return request.Transfer.Stage, ""
	}
}

// seasonNumbers reads like "Season 2" or "Seasons 1, 2, 4".
func seasonNumbers(seasons []int) string {
	if len(seasons) == 0 {
		return ""
	}
	if len(seasons) == 1 {
		return seasonName(seasons[0])
	}
	numbers := make([]string, 0, len(seasons))
	for _, season := range slices.Sorted(slices.Values(seasons)) {
		numbers = append(numbers, strconv.Itoa(season))
	}
	return "Seasons " + strings.Join(numbers, ", ")
}

func summarize(page media.RequestPage) requestsSummary {
	count := strconv.Itoa(len(page.Requests))
	summary := requestsSummary{Count: count, Detail: page.Breakdown, Empty: len(page.Requests) == 0}
	summary.Headline, _, _ = strings.Cut(page.Breakdown, " · ")
	if summary.Empty {
		summary.Headline = "None yet"
	}
	if page.More {
		summary.Count += "+"
		summary.Detail = "Latest " + count + ": " + page.Breakdown
	}
	if page.Total != nil {
		summary.Count = strconv.FormatUint(*page.Total, 10)
	}
	return summary
}

func requestFilters(query media.RequestQuery, everyone bool) []screen.Filter {
	kind := string(query.Kind)
	if kind == "" {
		kind = "all"
	}
	filters := []screen.Filter{
		{Name: "kind", Label: "Media type", Selected: kind, Options: []screen.Option{
			{Value: "all", Label: "All"},
			{Value: string(media.Movie), Label: "Movies"},
			{Value: string(media.Series), Label: "TV"},
		}},
		{Name: "status", Label: "Status", Menu: true, Selected: string(query.Status), Options: []screen.Option{
			{Value: string(media.AnyStatus), Label: "All"},
			{Value: string(media.Pending), Label: "Pending"},
			{Value: string(media.Processing), Label: "Processing"},
			{Value: string(media.Ready), Label: "Ready"},
			{Value: string(media.Issues), Label: "Issues"},
		}},
	}
	if !everyone {
		return filters
	}
	scope := screen.Filter{Name: "scope", Label: "Requests", Selected: "mine", Options: []screen.Option{
		{Value: "mine", Label: "Yours"}, {Value: "all", Label: "All"},
	}}
	if query.Everyone {
		scope.Selected = "all"
	}
	return append([]screen.Filter{scope}, filters...)
}

func (v visit) order() (media.Order, error) {
	var input struct {
		Quality *int
		Seasons []int
	}
	if v.read(&input) != nil || input.Seasons != nil && len(input.Seasons) == 0 {
		return media.Order{}, media.ErrInvalid
	}
	return media.Order(input), nil
}

func (v visit) request() (any, error) {
	title, err := v.titleID()
	if err != nil {
		return nil, err
	}
	order, err := v.order()
	if err != nil {
		return nil, err
	}
	return nil, v.MakeRequest(v.Context(), v.session, title, order)
}

func (v visit) editRequest() (any, error) {
	request, err := v.number("id")
	if err != nil {
		return nil, err
	}
	order, err := v.order()
	if err != nil {
		return nil, err
	}
	saved, err := v.EditRequest(v.Context(), v.session, request, order)
	if err != nil || order.Seasons == nil {
		return nil, err
	}
	slices.Sort(order.Seasons)
	slices.Sort(saved.Seasons)
	if slices.Equal(order.Seasons, saved.Seasons) {
		return nil, nil
	}
	return screen.Notice{Message: "The request was saved. Some of those seasons were already requested or available."}, nil
}

func (v visit) deleteRequest() (any, error) {
	id, err := v.number("id")
	if err != nil {
		return nil, err
	}
	return nil, v.DeleteRequest(v.Context(), v.session, id)
}
