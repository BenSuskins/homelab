package httpapi

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

// sessionHeader carries a person's catalogue session both ways.
const sessionHeader = "X-Homelab-Media"

// visit is one person's call to the catalogue.
type visit struct {
	*http.Request
	media.Catalogue
	session  *media.Session
	products *media.Products
}

// serve answers with a screen, or with nil when there is nothing to show.
type serve func(visit) (any, error)

func catalogueRoutes(products *media.Products) []addon.Operation {
	routes := map[string]serve{
		"POST session":                         visit.signIn,
		"POST session/end":                     visit.signOut,
		"GET discover":                         visit.discover,
		"GET discover/suggestions":             visit.suggestions,
		"GET discover/{feed}/{kind}":           visit.feed,
		"GET genres/{kind}":                    visit.genres,
		"GET genres/{kind}/{genre}":            visit.genre,
		"GET search":                           visit.search,
		"GET match/{kind}":                     visit.match,
		"GET titles/{kind}/{id}":               visit.title,
		"GET titles/{kind}/{id}/card":          visit.card,
		"POST titles/{kind}/{id}/request":      visit.request,
		"POST titles/{kind}/{id}/delete/{rec}": visit.deleteTitle,
		"GET requests":                         visit.requests,
		"POST requests/{id}":                   visit.editRequest,
		"POST requests/{id}/delete":            visit.deleteRequest,
	}
	operations := make([]addon.Operation, 0, len(routes))
	for pattern, show := range routes {
		method, path, _ := strings.Cut(pattern, " ")
		operations = append(operations, addon.Operation{
			Pattern: method + " /v1/media/" + path, Audience: addon.Members, Handle: visiting(products, show),
		})
	}
	return operations
}

func visiting(products *media.Products, show serve) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		catalogue := products.Catalogue()
		if catalogue == nil {
			missing(response, "a media catalogue")
			return
		}
		session := &media.Session{Token: request.Header.Get(sessionHeader)}
		value, err := show(visit{request, catalogue, session, products})
		response.Header().Set(sessionHeader, session.Token)
		switch {
		case err != nil:
			refuse(response, catalogue.Name(), err)
		case value == nil:
			response.WriteHeader(http.StatusNoContent)
		default:
			write(response, http.StatusOK, value)
		}
	}
}

func refuse(response http.ResponseWriter, product string, err error) {
	status, failure := http.StatusBadGateway, screen.Failure{Message: product + " is unavailable. Try again shortly."}
	switch {
	case errors.Is(err, media.ErrSignedOut):
		status = http.StatusUnauthorized
		failure = screen.Failure{Message: "Sign in to media to continue.", SignIn: true}
	case errors.Is(err, media.ErrNoAccess):
		status, failure.Message = http.StatusForbidden, "You don't have permission to do that."
	case errors.Is(err, media.ErrChanged):
		status, failure.Message = http.StatusConflict, "This changed since you opened it. Check it and try again."
	case errors.Is(err, media.ErrInvalid):
		status, failure.Message = http.StatusBadRequest, "That is not possible."
	}
	var refusal media.Refusal
	if errors.As(err, &refusal) {
		failure.Message = refusal.Message
	}
	write(response, status, failure)
}

func (v visit) signIn() (any, error) {
	var input struct{ Token string }
	if v.read(&input) != nil || input.Token == "" {
		return nil, media.ErrInvalid
	}
	return nil, v.SignIn(v.Context(), v.session, input.Token)
}

func (v visit) signOut() (any, error) { return nil, v.SignOut(v.Context(), v.session) }

func (v visit) read(target any) error {
	return json.NewDecoder(io.LimitReader(v.Body, 1<<16)).Decode(target)
}

func (v visit) kind() (media.Kind, error) {
	kind := media.Kind(v.PathValue("kind"))
	if kind != media.Movie && kind != media.Series {
		return "", media.ErrInvalid
	}
	return kind, nil
}

// number reads a positive number from the path.
func (v visit) number(name string) (int, error) {
	return positive(v.PathValue(name))
}

func positive(text string) (int, error) {
	value, err := strconv.Atoi(text)
	if err != nil || value <= 0 {
		return 0, media.ErrInvalid
	}
	return value, nil
}

func (v visit) titleID() (media.TitleID, error) {
	kind, err := v.kind()
	if err != nil {
		return media.TitleID{}, err
	}
	id, err := v.number("id")
	return media.TitleID{Kind: kind, ID: id}, err
}

func titlePath(title media.TitleID) string {
	return "media/titles/" + string(title.Kind) + "/" + strconv.Itoa(title.ID)
}

// titleCard is a title in a list. Path opens its page.
type titleCard struct {
	Path     string           `json:"path"`
	Title    string           `json:"title"`
	Overview string           `json:"overview,omitempty"`
	Poster   string           `json:"poster,omitempty"`
	Badge    *addon.Component `json:"badge,omitempty"`
}

func presentTitle(title media.Title) titleCard {
	return titleCard{
		Path: titlePath(title.TitleID), Title: title.Name, Overview: title.Overview, Poster: title.Poster,
		Badge: presentBadge(title.Badge),
	}
}

func presentTitles(titles []media.Title) []titleCard {
	cards := make([]titleCard, 0, len(titles))
	for _, title := range titles {
		cards = append(cards, presentTitle(title))
	}
	return cards
}

func presentBadge(badge *media.Badge) *addon.Component {
	if badge == nil {
		return nil
	}
	return &addon.Component{Symbol: badge.Symbol, Label: badge.Label, Tone: badge.Tone}
}

type discoverPage struct {
	Search string `json:"search"`
	// Suggestions is the path of a suggestionsPage.
	Suggestions string `json:"suggestions"`
	Heading     string `json:"heading"`
	// Sections are alternatives, so the app shows one at a time.
	Sections []discoverSection `json:"sections"`
}

type discoverSection struct {
	Label string `json:"label"`
	// Featured is the path of the titles to show straight away.
	Featured string        `json:"featured"`
	Rows     []discoverRow `json:"rows"`
}

// discoverRow points at a page of titles, or of genres. Title is that page's own.
type discoverRow struct {
	Label  string `json:"label"`
	Title  string `json:"title"`
	Path   string `json:"path"`
	Genres bool   `json:"genres"`
}

func (v visit) discover() (any, error) {
	page := discoverPage{
		Search: "Search movies and TV", Suggestions: "media/discover/suggestions", Heading: "Browse",
	}
	for _, kind := range []media.Kind{media.Movie, media.Series} {
		section := discoverSection{Label: kindName(kind), Featured: feedPath(media.Popular, kind)}
		for _, feed := range []media.Feed{media.Popular, media.Trending, media.Upcoming} {
			section.Rows = append(section.Rows, discoverRow{
				Label: feedNames[feed], Title: feedTitle(feed, kind), Path: feedPath(feed, kind),
			})
		}
		section.Rows = append(section.Rows, discoverRow{
			Label: "Genres", Title: genresTitle(kind), Path: "media/genres/" + string(kind), Genres: true,
		})
		page.Sections = append(page.Sections, section)
	}
	return page, nil
}

func kindName(kind media.Kind) string {
	if kind == media.Series {
		return "TV shows"
	}
	return "Movies"
}

var feedNames = map[media.Feed]string{
	media.Popular: "Popular", media.Trending: "Trending", media.Upcoming: "Upcoming",
}

func feedPath(feed media.Feed, kind media.Kind) string {
	return "media/discover/" + string(feed) + "/" + string(kind)
}

func feedTitle(feed media.Feed, kind media.Kind) string {
	if kind == media.Series {
		return feedNames[feed] + " TV shows"
	}
	return feedNames[feed] + " movies"
}

func genresTitle(kind media.Kind) string {
	if kind == media.Series {
		return "TV genres"
	}
	return "Movie genres"
}

type titlesPage struct {
	Title  string      `json:"title"`
	Titles []titleCard `json:"titles"`
	// Next is the path of the next page, if there is one.
	Next  string       `json:"next,omitempty"`
	Empty screen.Empty `json:"empty"`
}

func (v visit) page() (int, error) {
	value := v.URL.Query().Get("page")
	if value == "" {
		return 1, nil
	}
	page, err := strconv.Atoi(value)
	if err != nil || page < 1 {
		return 0, media.ErrInvalid
	}
	return page, nil
}

func presentPage(title, path string, page int, found media.TitlePage) titlesPage {
	result := titlesPage{
		Title: title, Titles: presentTitles(found.Titles),
		Empty: screen.Empty{Title: "No titles found", Message: "Pull down to refresh.", Symbol: "film"},
	}
	if len(found.Titles) > 0 && (found.Pages == 0 || page < found.Pages) {
		result.Next = path + "?page=" + strconv.Itoa(page+1)
	}
	return result
}

func (v visit) feed() (any, error) {
	kind, err := v.kind()
	if err != nil {
		return nil, err
	}
	page, err := v.page()
	if err != nil {
		return nil, err
	}
	feed := media.Feed(v.PathValue("feed"))
	found, err := v.Discover(v.Context(), v.session, feed, kind, page)
	if err != nil {
		return nil, err
	}
	return presentPage(feedTitle(feed, kind), feedPath(feed, kind), page, found), nil
}

type genresPage struct {
	Title  string      `json:"title"`
	Genres []genreCard `json:"genres"`
}

type genreCard struct {
	Path  string `json:"path"`
	Title string `json:"title"`
	Image string `json:"image,omitempty"`
}

func (v visit) genres() (any, error) {
	kind, err := v.kind()
	if err != nil {
		return nil, err
	}
	genres, err := v.Genres(v.Context(), v.session, kind)
	if err != nil {
		return nil, err
	}
	page := genresPage{Title: genresTitle(kind), Genres: make([]genreCard, 0, len(genres))}
	for _, genre := range genres {
		page.Genres = append(page.Genres, genreCard{
			Path: genrePath(kind, genre.ID, genre.Name), Title: genre.Name, Image: genre.Image,
		})
	}
	return page, nil
}

// genrePath carries the name, so the page has a title without another lookup.
func genrePath(kind media.Kind, genre int, name string) string {
	return "media/genres/" + string(kind) + "/" + strconv.Itoa(genre) + "?" + url.Values{"name": {name}}.Encode()
}

func (v visit) genre() (any, error) {
	kind, err := v.kind()
	if err != nil {
		return nil, err
	}
	genre, err := v.number("genre")
	if err != nil {
		return nil, err
	}
	page, err := v.page()
	if err != nil {
		return nil, err
	}
	found, err := v.Genre(v.Context(), v.session, kind, genre, page)
	if err != nil {
		return nil, err
	}
	name := v.URL.Query().Get("name")
	result := presentPage(name, "", page, found)
	if result.Next != "" {
		result.Next = genrePath(kind, genre, name) + "&page=" + strconv.Itoa(page+1)
	}
	return result, nil
}

// suggestionsPage mixes every shelf into Titles, and gives the shelves with their reasons too.
type suggestionsPage struct {
	Title   string      `json:"title"`
	Titles  []titleCard `json:"titles"`
	Shelves []shelf     `json:"shelves"`
}

type shelf struct {
	Title  string      `json:"title"`
	Titles []titleCard `json:"titles"`
}

func (v visit) suggestions() (any, error) {
	watched := v.products.Watched(v.Context(), libraryAccess(v.Request))
	shelves, err := v.Suggest(v.Context(), v.session, watched)
	if err != nil {
		return nil, err
	}
	return presentSuggestions(shelves), nil
}

func presentSuggestions(shelves []media.Shelf) suggestionsPage {
	page := suggestionsPage{Title: "For you", Titles: []titleCard{}, Shelves: make([]shelf, 0, len(shelves))}
	longest := 0
	for _, row := range shelves {
		page.Shelves = append(page.Shelves, shelf{row.Name, presentTitles(row.Titles)})
		longest = max(longest, len(row.Titles))
	}
	// One from each shelf in turn, so that the first few titles have different reasons.
	seen := map[media.TitleID]bool{}
	for index := range longest {
		for _, row := range shelves {
			if index < len(row.Titles) && !seen[row.Titles[index].TitleID] {
				seen[row.Titles[index].TitleID] = true
				page.Titles = append(page.Titles, presentTitle(row.Titles[index]))
			}
		}
	}
	return page
}

type searchPage struct {
	Groups []searchGroup `json:"groups"`
}

// searchGroup is one tab of the results.
type searchGroup struct {
	Label  string       `json:"label"`
	Titles []titleCard  `json:"titles"`
	Empty  screen.Empty `json:"empty"`
}

func (v visit) search() (any, error) {
	titles, err := v.Search(v.Context(), v.session, v.URL.Query().Get("query"))
	if err != nil {
		return nil, err
	}
	group := func(label, missing string, kinds ...media.Kind) searchGroup {
		result := searchGroup{Label: label, Titles: []titleCard{}, Empty: screen.Empty{
			Title: "No " + missing + " found", Message: "Try another movie or TV title.", Symbol: "magnifyingglass",
		}}
		for _, title := range titles {
			for _, kind := range kinds {
				if title.Kind == kind {
					result.Titles = append(result.Titles, presentTitle(title))
				}
			}
		}
		return result
	}
	return searchPage{[]searchGroup{
		group("All", "titles", media.Movie, media.Series),
		group("Movies", "movies", media.Movie),
		group("TV", "TV", media.Series),
	}}, nil
}

func matchPath(kind media.Kind, name string) string {
	return "media/match/" + string(kind) + "?" + url.Values{"name": {name}}.Encode()
}

func (v visit) match() (any, error) {
	kind, err := v.kind()
	if err != nil {
		return nil, err
	}
	title, err := media.Match(v.Context(), v.Catalogue, v.session, v.URL.Query().Get("name"), kind)
	if err != nil {
		return nil, err
	}
	var result struct {
		Title *titleCard `json:"title,omitempty"`
	}
	if title != nil {
		card := presentTitle(*title)
		result.Title = &card
	}
	return result, nil
}
