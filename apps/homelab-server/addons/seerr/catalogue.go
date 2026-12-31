package seerr

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

// Catalogue adapts Seerr to the media catalogue port.
type Catalogue struct{ provider client }

func (c Catalogue) Name() string { return "Seerr" }

func (c Catalogue) SignIn(ctx context.Context, visitor *media.Session, token string) error {
	visitor.Token = ""
	err := c.provider.visit(visitor).call(ctx, http.MethodPost, "auth/plex", map[string]string{"authToken": token}, nil)
	if err == nil && visitor.Token == "" {
		return media.ErrUnavailable
	}
	return explain(err)
}

func (c Catalogue) SignOut(ctx context.Context, visitor *media.Session) error {
	return explain(c.provider.visit(visitor).call(ctx, http.MethodPost, "auth/logout", struct{}{}, nil))
}

func (c Catalogue) Search(ctx context.Context, visitor *media.Session, query string) ([]media.Title, error) {
	page, err := c.titles(ctx, visitor, "search", url.Values{"query": {query}}, "")
	return page.Titles, err
}

func (c Catalogue) Discover(
	ctx context.Context, visitor *media.Session, feed media.Feed, kind media.Kind, page int,
) (media.TitlePage, error) {
	query := url.Values{"page": {strconv.Itoa(page)}}
	switch feed {
	case media.Trending:
		query.Set("mediaType", string(kind))
		query.Set("timeWindow", "week")
		return c.titles(ctx, visitor, "discover/trending", query, kind)
	case media.Upcoming:
		return c.titles(ctx, visitor, discoverPath(kind)+"/upcoming", query, kind)
	case media.Popular:
		return c.titles(ctx, visitor, discoverPath(kind), query, kind)
	default:
		return media.TitlePage{}, media.ErrInvalid
	}
}

func discoverPath(kind media.Kind) string {
	if kind == media.Series {
		return "discover/tv"
	}
	return "discover/movies"
}

func (c Catalogue) Genre(
	ctx context.Context, visitor *media.Session, kind media.Kind, genre, page int,
) (media.TitlePage, error) {
	route := discoverPath(kind) + "/genre/" + strconv.Itoa(genre)
	return c.titles(ctx, visitor, route, url.Values{"page": {strconv.Itoa(page)}}, kind)
}

func (c Catalogue) titles(
	ctx context.Context, visitor *media.Session, route string, query url.Values, kind media.Kind,
) (media.TitlePage, error) {
	// Seerr rejects "+" as a space. Encode has already escaped literal pluses.
	encoded := strings.ReplaceAll(query.Encode(), "+", "%20")
	var page catalogPage
	if err := c.provider.visit(visitor).get(ctx, route+"?"+encoded, &page); err != nil {
		return media.TitlePage{}, explain(err)
	}
	cards := catalogCards(page.Results, string(kind))
	return media.TitlePage{Titles: titlesFrom(cards), Pages: page.TotalPages}, nil
}

func (c Catalogue) Genres(ctx context.Context, visitor *media.Session, kind media.Kind) ([]media.Genre, error) {
	var found []struct {
		genre
		Backdrops []string
	}
	if err := c.provider.visit(visitor).get(ctx, "discover/genreslider/"+string(kind), &found); err != nil {
		return nil, explain(err)
	}
	genres := make([]media.Genre, 0, len(found))
	for _, entry := range found {
		value := media.Genre{ID: entry.ID, Name: entry.Name}
		if len(entry.Backdrops) > 0 {
			value.Image = entry.Backdrops[0]
		}
		genres = append(genres, value)
	}
	return genres, nil
}

func (c Catalogue) Suggest(
	ctx context.Context, visitor *media.Session, watched []media.TitleID,
) ([]media.Shelf, error) {
	rows, err := c.provider.visit(visitor).picks(ctx, watched)
	if err != nil {
		return nil, explain(err)
	}
	shelves := make([]media.Shelf, 0, len(rows))
	for _, row := range rows {
		shelves = append(shelves, media.Shelf{Name: row.Title, Titles: titlesFrom(row.Titles)})
	}
	return shelves, nil
}

func (c Catalogue) Title(ctx context.Context, visitor *media.Session, title media.TitleID) (media.Title, error) {
	var found candidate
	route := string(title.Kind) + "/" + strconv.Itoa(title.ID)
	if err := c.provider.visit(visitor).get(ctx, route, &found); err != nil {
		return media.Title{}, explain(err)
	}
	result := titleFrom(found.ready(string(title.Kind)))
	result.TVDB = found.ExternalIDs.TVDBID
	return result, nil
}

// titlePage holds what a title page shows beyond a card.
type titlePage struct {
	candidate
	BackdropPath  string
	Genres        []genre
	Credits       struct{ Cast []castMember }
	RelatedVideos []struct{ Site, Type, Key string }
}

type castMember struct{ Name, Character, ProfilePath string }

func (p titlePage) trailer() string {
	for _, video := range p.RelatedVideos {
		if video.Site == "YouTube" && video.Type == "Trailer" && video.Key != "" {
			return "https://www.youtube.com/watch?" + url.Values{"v": {video.Key}}.Encode()
		}
	}
	return ""
}

func (c Catalogue) Details(
	ctx context.Context, visitor *media.Session, title media.TitleID, request int,
) (media.TitleDetails, error) {
	plan, err := c.provider.visit(visitor).present(ctx, string(title.Kind), title.ID, request)
	if err != nil {
		return media.TitleDetails{}, explain(err)
	}
	var page titlePage
	if json.Unmarshal(plan.Details, &page) != nil {
		return media.TitleDetails{}, media.ErrUnavailable
	}
	details := media.TitleDetails{
		Title:    titleFrom(page.ready(string(title.Kind))),
		Backdrop: page.BackdropPath, Trailer: page.trailer(), Summary: plan.Summary,
		Notice: plan.Notice, SeasonsHeading: plan.SeasonHeading, Requested: seasonsFrom(plan.Requested),
		RequestLabel: plan.RequestLabel, More: plan.More, Remaining: seasonsFrom(plan.Remaining),
		RequestQuality: plan.RequestProfile, DefaultQuality: plan.DefaultLabel, EditableSeasons: plan.EditSeasons,
		CanEdit: plan.Edit, CanDeleteRequest: plan.DeleteRequest, Record: plan.DeleteTitle,
	}
	for _, entry := range page.Genres {
		details.Genres = append(details.Genres, entry.Name)
	}
	for _, member := range page.Credits.Cast {
		details.Cast = append(details.Cast, media.CastMember{
			Name: member.Name, Character: member.Character, Photo: member.ProfilePath,
		})
	}
	for _, option := range plan.Profiles {
		details.Qualities = append(details.Qualities, media.Quality(option))
	}
	if plan.Current != nil {
		current := requestFrom(*plan.Current)
		details.Request, details.QualityName = &current, plan.Quality
	}
	return details, nil
}

func (c Catalogue) Delete(ctx context.Context, visitor *media.Session, title media.TitleID, record int) error {
	return explain(c.provider.visit(visitor).deleteTitle(ctx, string(title.Kind), title.ID, record))
}

func (c Catalogue) Requests(
	ctx context.Context, visitor *media.Session, query media.RequestQuery,
) (media.RequestPage, error) {
	kind, scope := "all", "mine"
	if query.Kind != "" {
		kind = string(query.Kind)
	}
	if query.Everyone {
		scope = "all"
	}
	if _, known := filters[string(query.Status)]; !known {
		return media.RequestPage{}, media.ErrInvalid
	}
	found, err := c.provider.visit(visitor).requests(ctx, string(query.Status), kind, scope, query.Offset)
	if err != nil {
		return media.RequestPage{}, explain(err)
	}
	page := media.RequestPage{
		Requests: make([]media.Request, 0, len(found.rows)), Breakdown: summarize(found.rows),
		Total: found.total, Next: found.next, More: found.more, SeesEveryone: found.manages,
	}
	for _, row := range found.rows {
		page.Requests = append(page.Requests, requestFrom(row))
	}
	return page, nil
}

func (c Catalogue) MakeRequest(
	ctx context.Context, visitor *media.Session, title media.TitleID, order media.Order,
) error {
	choice := selection{Profile: order.Quality, Seasons: order.Seasons}
	_, err := c.provider.visit(visitor).create(ctx, string(title.Kind), title.ID, choice)
	return explain(err)
}

func (c Catalogue) EditRequest(
	ctx context.Context, visitor *media.Session, request int, order media.Order,
) (media.Request, error) {
	choice := selection{Profile: order.Quality, Seasons: order.Seasons}
	item, err := c.provider.visit(visitor).edit(ctx, request, choice)
	if err != nil {
		return media.Request{}, explain(err)
	}
	return requestFrom(item), nil
}

func (c Catalogue) DeleteRequest(ctx context.Context, visitor *media.Session, request int) error {
	return explain(c.provider.visit(visitor).remove(ctx, request))
}

func (c Catalogue) Imports(ctx context.Context, visitor *media.Session) (map[string]string, error) {
	page, err := c.provider.visit(visitor).requests(ctx, "all", "all", "mine", 0)
	if err != nil {
		return nil, explain(err)
	}
	readings := map[string]string{}
	for _, row := range page.rows {
		for download, reading := range row.LibraryReadings {
			// The newest request comes first.
			if _, found := readings[download]; !found {
				readings[download] = reading
			}
		}
	}
	return readings, nil
}

// deleteDenied is Seerr's message when it answers 401 to somebody who is signed in.
const deleteDenied = "You do not have permission to delete this request."

func explain(err error) error {
	var failure rejection
	if err == nil {
		return nil
	}
	if !errors.As(err, &failure) {
		return media.ErrUnavailable
	}
	var body struct{ Message string }
	if json.Unmarshal(failure.body, &body) != nil {
		body.Message = ""
	}
	reason := media.ErrUnavailable
	switch failure.status {
	case http.StatusUnauthorized:
		if body.Message != deleteDenied {
			return media.ErrSignedOut
		}
		reason = media.ErrNoAccess
	case http.StatusForbidden:
		reason = media.ErrNoAccess
	case http.StatusConflict:
		reason = media.ErrChanged
	case http.StatusBadRequest:
		reason = media.ErrInvalid
	}
	if body.Message == "" {
		return reason
	}
	return media.Refusal{Reason: reason, Message: body.Message}
}

func titlesFrom(cards []card) []media.Title {
	titles := make([]media.Title, 0, len(cards))
	for _, item := range cards {
		titles = append(titles, titleFrom(item))
	}
	return titles
}

func titleFrom(item card) media.Title {
	return media.Title{
		TitleID: media.TitleID{Kind: media.Kind(item.Kind), ID: item.ID},
		Name:    item.Title, Overview: item.Overview, Poster: item.Poster, Badge: badgeFrom(item.Badge),
	}
}

func badgeFrom(component *addon.Component) *media.Badge {
	if component == nil {
		return nil
	}
	return &media.Badge{Symbol: component.Symbol, Label: component.Label, Tone: component.Tone}
}

func seasonsFrom(entries []season) []media.Season {
	seasons := make([]media.Season, 0, len(entries))
	for _, entry := range entries {
		seasons = append(seasons, media.Season(entry))
	}
	return seasons
}

func requestFrom(item mediaRequest) media.Request {
	request := media.Request{
		ID: item.ID, Title: media.TitleID{Kind: media.Kind(item.kind())}, UltraHD: item.ultra(),
		Subtitle: item.Subtitle, Cover: badgeFrom(item.Cover), Quality: item.ProfileID,
	}
	if item.Media != nil {
		request.Name = recommendationTitle(item.Media.Title, item.Media.Name)
		if item.Media.TMDB != nil {
			request.Title.ID = *item.Media.TMDB
		}
	}
	for index := range item.Badges {
		request.Badges = append(request.Badges, *badgeFrom(&item.Badges[index]))
	}
	for _, entry := range item.Seasons {
		request.Seasons = append(request.Seasons, entry.Number)
	}
	if item.Transfer != nil {
		request.Transfer = &media.Transfer{Label: item.Transfer.Label, Fraction: item.Transfer.Fraction}
	}
	return request
}
