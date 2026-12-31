package httpapi

import (
	"net/url"
	"slices"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

type requestsPage struct {
	Title    string          `json:"title"`
	Summary  requestsSummary `json:"summary"`
	Filters  []screen.Filter `json:"filters"`
	Requests []requestCard   `json:"requests"`
	Next     string          `json:"next,omitempty"`
	Empty    screen.Empty    `json:"empty"`
}

type requestsSummary struct {
	Count string `json:"count"`
	// Headline fits on one line. It is the status that matters most.
	Headline string `json:"headline"`
	Detail   string `json:"detail"`
	Empty    bool   `json:"empty"`
}

type requestCard struct {
	ID       int              `json:"id"`
	Title    string           `json:"title"`
	Subtitle string           `json:"subtitle,omitempty"`
	Badge    *addon.Component `json:"badge,omitempty"`
	Status   requestStatus    `json:"status"`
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
		Title: "Your requests", Summary: summarize(page), Filters: requestFilters(query, page.SeesEveryone),
		Requests: make([]requestCard, 0, len(page.Requests)),
		Empty: screen.Empty{
			Title: "No requests yet", Message: "Titles you request will appear here.", Symbol: "tray",
		},
	}
	if query.Everyone {
		result.Title = "All requests"
	}
	if query.Kind != "" || query.Status != media.AnyStatus {
		result.Empty.Title, result.Empty.Message = "No matching requests", "Try a different status or media type."
	}
	for _, request := range page.Requests {
		result.Requests = append(result.Requests, presentRequest(request))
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

func presentRequest(request media.Request) requestCard {
	card := requestCard{
		ID: request.ID, Title: request.Name, Subtitle: request.Subtitle, Badge: presentBadge(request.Cover),
		Status: presentStatus(request),
	}
	if card.Title == "" {
		card.Title = "Media request"
	}
	if request.Title.ID > 0 && request.Title.Kind != "" {
		path := titlePath(request.Title)
		card.Path, card.Card = path+"?request="+strconv.Itoa(request.ID), path+"/card"
	}
	return card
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
