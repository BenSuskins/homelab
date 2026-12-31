package seerr

import (
	"context"
	"net/http"
	"strconv"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

type shelf struct {
	ID     string `json:"id"`
	Title  string `json:"title"`
	Titles []card `json:"titles"`
}
type source struct {
	name  string
	seeds []identity
}
type genre struct {
	ID   int
	Name string
}
type ranking struct {
	excluded map[identity]bool
	rows     []shelf
	gems     []card
}

type genrePreferences struct {
	used   map[identity]bool
	counts map[string]map[int]int
	names  map[string]map[int]string
	best   map[string]int
}

func (ranking *ranking) add(id, name, kind string, items []candidate) {
	row := shelf{ID: id, Title: name}
	for _, entry := range items {
		item := entry.ready(kind)
		if item.ID <= 0 || item.Title == "" {
			continue
		}
		if info := entry.MediaInfo; info != nil &&
			(info.Status > 1 || info.Status4K > 1 || len(info.Requests) > 0) {
			ranking.excluded[item.key()] = true
		}
		if entry.VoteAverage >= 7 && entry.VoteCount >= 30 && entry.VoteCount <= 500 {
			ranking.gems = append(ranking.gems, item)
		}
		row.Titles = append(row.Titles, item)
	}
	ranking.rows = append(ranking.rows, row)
}

func (ranking ranking) shelves() []shelf {
	seen := map[identity]bool{}
	selectTitles := func(items []card, limit int) []card {
		var result []card
		for _, item := range items {
			key := item.key()
			if seen[key] || ranking.excluded[key] {
				continue
			}
			seen[key] = true
			result = append(result, item)
			if len(result) == limit {
				break
			}
		}
		return result
	}
	hidden := selectTitles(ranking.gems, 8)
	if len(hidden) < 3 {
		clear(seen)
		hidden = nil
	}
	rows := []shelf{}
	for _, row := range ranking.rows {
		row.Titles = selectTitles(row.Titles, 10)
		if len(row.Titles) > 0 {
			rows = append(rows, row)
		}
	}
	if len(hidden) > 0 {
		rows = append(rows, shelf{"gems", "Hidden gems", hidden})
	}
	return rows
}

func (provider client) picks(response http.ResponseWriter, request *http.Request, history History) {
	session := provider.session(response, request)
	ctx := request.Context()
	var viewer account
	if err := session.get(ctx, "auth/me", &viewer); err != nil {
		writeFailure(response, err)
		return
	}

	ranking := ranking{excluded: map[identity]bool{}}
	watched := source{name: "watched"}
	access := media.LibraryAccess{
		Device: request.Header.Get("X-Homelab-Device"), Token: request.Header.Get("X-Homelab-Library"),
	}
	for _, item := range history(ctx, access) {
		key := identity{string(item.Kind), item.ID}
		watched.seeds = append(watched.seeds, key)
		ranking.excluded[key] = true
	}
	requested := session.requestedSeeds(ctx, viewer, &ranking)
	preferences := genrePreferences{
		used:   map[identity]bool{},
		counts: map[string]map[int]int{"movie": {}, "tv": {}},
		names:  map[string]map[int]string{"movie": {}, "tv": {}},
		best:   map[string]int{},
	}
	for _, group := range []source{watched, requested} {
		session.recommendations(ctx, group, &ranking, &preferences)
	}
	for _, kind := range []string{"movie", "tv"} {
		genreID := preferences.best[kind]
		if genreID == 0 {
			continue
		}
		path, label := "movies", "Movies"
		if kind == "tv" {
			path, label = "tv", "TV"
		}
		var suggestions catalogPage
		route := "discover/" + path + "/genre/" + strconv.Itoa(genreID) + "?page=1"
		if session.get(ctx, route, &suggestions) == nil {
			ranking.add(kind, "More "+preferences.names[kind][genreID]+" · "+label, kind, suggestions.Results)
		}
	}
	send(response, ranking.shelves())
}

func (session *session) requestedSeeds(ctx context.Context, viewer account, ranking *ranking) source {
	requested := source{name: "requested"}
	var page struct{ Results []mediaRequest }
	path := "request?take=100&skip=0&filter=all&mediaType=all&sort=added&sortDirection=desc&requestedBy=" + strconv.Itoa(
		viewer.ID,
	)
	if session.get(ctx, path, &page) != nil {
		return requested
	}
	for _, item := range page.Results {
		if item.Media == nil || item.Media.TMDB == nil ||
			item.RequestedBy != nil && item.RequestedBy.ID != viewer.ID {
			continue
		}
		kind := item.Media.Type
		if kind == "" {
			kind = item.Type
		}
		key := identity{kind, *item.Media.TMDB}
		ranking.excluded[key] = true
		if item.Status != 3 && item.Status != 4 {
			requested.seeds = append(requested.seeds, key)
		}
	}
	return requested
}

func (session *session) recommendations(ctx context.Context, group source, ranking *ranking, preferences *genrePreferences) {
	attempts, found := 0, false
	for _, key := range group.seeds {
		if attempts >= 3 || ctx.Err() != nil {
			break
		}
		if preferences.used[key] || preferences.counts[key.Kind] == nil || key.ID <= 0 {
			continue
		}
		preferences.used[key] = true
		attempts++
		route := key.Kind + "/" + strconv.Itoa(key.ID)
		var detail struct {
			Title, Name string
			Genres      []genre
		}
		if session.get(ctx, route, &detail) != nil {
			continue
		}
		preferences.recordGenres(key.Kind, detail.Genres)
		if found {
			continue
		}
		var suggestions catalogPage
		if session.get(ctx, route+"/recommendations?page=1", &suggestions) != nil ||
			len(suggestions.Results) == 0 {
			continue
		}
		ranking.add(group.name, "Because you "+group.name+" "+recommendationTitle(detail.Title, detail.Name), key.Kind, suggestions.Results)
		found = true
	}
}

func recommendationTitle(title, name string) string {
	if title != "" {
		return title
	}
	return name
}

func (preferences *genrePreferences) recordGenres(kind string, genres []genre) {
	for _, genre := range genres {
		if genre.ID <= 0 {
			continue
		}
		scores := preferences.counts[kind]
		scores[genre.ID]++
		preferences.names[kind][genre.ID] = genre.Name
		if scores[genre.ID] > scores[preferences.best[kind]] {
			preferences.best[kind] = genre.ID
		}
	}
}
