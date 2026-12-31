package seerr

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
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
	return media.TitlePage{Titles: page.titles(kind), Pages: page.TotalPages}, nil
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
	shelves, err := c.provider.visit(visitor).picks(ctx, watched)
	if err != nil {
		return nil, explain(err)
	}
	return shelves, nil
}

func (c Catalogue) Title(ctx context.Context, visitor *media.Session, title media.TitleID) (media.Title, error) {
	var found candidate
	route := string(title.Kind) + "/" + strconv.Itoa(title.ID)
	if err := c.provider.visit(visitor).get(ctx, route, &found); err != nil {
		return media.Title{}, explain(err)
	}
	return found.title(title.Kind), nil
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
	plan, err := c.provider.visit(visitor).present(ctx, title, request)
	if err != nil {
		return media.TitleDetails{}, explain(err)
	}
	var page titlePage
	if json.Unmarshal(plan.Details, &page) != nil {
		return media.TitleDetails{}, media.ErrUnavailable
	}
	details := media.TitleDetails{
		Title:    page.title(title.Kind),
		Backdrop: page.BackdropPath, Trailer: page.trailer(), Summary: plan.Summary,
		Notice: plan.Notice, SeasonsHeading: plan.SeasonHeading, Requested: plan.Requested,
		RequestLabel: plan.RequestLabel, More: plan.More, Remaining: plan.Remaining,
		RequestQuality: plan.RequestProfile, DefaultQuality: plan.DefaultLabel, EditableSeasons: plan.EditSeasons,
		Qualities: plan.Profiles,
		CanEdit:   plan.Edit, CanDeleteRequest: plan.DeleteRequest, Record: plan.DeleteTitle,
	}
	if info := page.MediaInfo; info != nil {
		details.Link = libraryLink(info.URL, info.URL4K)
	}
	for _, entry := range page.Genres {
		details.Genres = append(details.Genres, entry.Name)
	}
	for _, member := range page.Credits.Cast {
		details.Cast = append(details.Cast, media.CastMember{
			Name: member.Name, Character: member.Character, Photo: member.ProfilePath,
		})
	}
	if plan.Current != nil {
		current := requestFrom(*plan.Current)
		details.Request, details.QualityName = &current, plan.Quality
	}
	return details, nil
}

// libraryLink picks the first web address. Anything else can't be opened from the app.
func libraryLink(addresses ...string) string {
	for _, address := range addresses {
		if strings.HasPrefix(address, "https://") {
			return address
		}
	}
	return ""
}

func (c Catalogue) Delete(ctx context.Context, visitor *media.Session, title media.TitleID, record int) error {
	return explain(c.provider.visit(visitor).deleteTitle(ctx, title, record))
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
	err := c.provider.visit(visitor).create(ctx, title, choice)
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

func requestFrom(item mediaRequest) media.Request {
	request := media.Request{
		ID: item.ID, Title: media.TitleID{Kind: item.kind()}, UltraHD: item.ultra(),
		Status: requestStatus(item.Category), Cover: item.Cover, Quality: item.ProfileID,
	}
	if item.Media != nil {
		request.Name = firstName(item.Media.Title, item.Media.Name)
		if item.Media.TMDB != nil {
			request.Title.ID = *item.Media.TMDB
		}
		// The date of a series is the date of its first episode, whatever was requested later.
		added, err := time.Parse(time.RFC3339, item.Media.AddedAt)
		if err == nil && item.kind() == media.Movie {
			request.Added = added
		}
	}
	for _, entry := range item.Seasons {
		request.Seasons = append(request.Seasons, entry.Number)
	}
	if item.Transfer != nil {
		request.Transfer = &media.Transfer{
			Stage: item.Transfer.Stage, Fraction: item.Transfer.Fraction, Remaining: remaining(item.Transfer.Remaining),
		}
	}
	return request
}

func requestStatus(category string) media.RequestStatus {
	switch category {
	case "issue":
		return media.Issues
	case "pending":
		return media.Pending
	case "ready":
		return media.Ready
	default:
		return media.Processing
	}
}
