package seerr

import (
	"context"
	"strconv"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

type source struct {
	name  string
	seeds []media.TitleID
}
type genre struct {
	ID   int
	Name string
}
type ranking struct {
	excluded map[media.TitleID]bool
	rows     []media.Shelf
	gems     []media.Title
}

type genrePreferences struct {
	used   map[media.TitleID]bool
	counts map[media.Kind]map[int]int
	names  map[media.Kind]map[int]string
	best   map[media.Kind]int
}

func (ranking *ranking) add(name string, kind media.Kind, items []candidate) {
	row := media.Shelf{Name: name}
	for _, entry := range items {
		item := entry.title(kind)
		if item.ID <= 0 || item.Name == "" {
			continue
		}
		if info := entry.MediaInfo; info != nil &&
			(info.Status > 1 || info.Status4K > 1 || len(info.Requests) > 0) {
			ranking.excluded[item.TitleID] = true
		}
		if entry.VoteAverage >= 7 && entry.VoteCount >= 30 && entry.VoteCount <= 500 {
			ranking.gems = append(ranking.gems, item)
		}
		row.Titles = append(row.Titles, item)
	}
	ranking.rows = append(ranking.rows, row)
}

func (ranking ranking) shelves() []media.Shelf {
	seen := map[media.TitleID]bool{}
	selectTitles := func(items []media.Title, limit int) []media.Title {
		var result []media.Title
		for _, item := range items {
			key := item.TitleID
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
	rows := []media.Shelf{}
	for _, row := range ranking.rows {
		row.Titles = selectTitles(row.Titles, 10)
		if len(row.Titles) > 0 {
			rows = append(rows, row)
		}
	}
	if len(hidden) > 0 {
		rows = append(rows, media.Shelf{Name: "Hidden gems", Titles: hidden})
	}
	return rows
}

func (session *session) picks(ctx context.Context, history []media.TitleID) ([]media.Shelf, error) {
	var viewer account
	if err := session.get(ctx, "auth/me", &viewer); err != nil {
		return nil, err
	}
	ranking := ranking{excluded: map[media.TitleID]bool{}}
	watched := source{name: "watched"}
	for _, item := range history {
		watched.seeds = append(watched.seeds, item)
		ranking.excluded[item] = true
	}
	requested := session.requestedSeeds(ctx, viewer, &ranking)
	preferences := genrePreferences{
		used:   map[media.TitleID]bool{},
		counts: map[media.Kind]map[int]int{media.Movie: {}, media.Series: {}},
		names:  map[media.Kind]map[int]string{media.Movie: {}, media.Series: {}},
		best:   map[media.Kind]int{},
	}
	for _, group := range []source{watched, requested} {
		session.recommendations(ctx, group, &ranking, &preferences)
	}
	for _, kind := range []media.Kind{media.Movie, media.Series} {
		genreID := preferences.best[kind]
		if genreID == 0 {
			continue
		}
		label := "Movies"
		if kind == media.Series {
			label = "TV"
		}
		var suggestions catalogPage
		route := discoverPath(kind) + "/genre/" + strconv.Itoa(genreID) + "?page=1"
		if session.get(ctx, route, &suggestions) == nil {
			ranking.add("More "+preferences.names[kind][genreID]+" · "+label, kind, suggestions.Results)
		}
	}
	return ranking.shelves(), nil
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
		key := media.TitleID{Kind: item.kind(), ID: *item.Media.TMDB}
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
		route := string(key.Kind) + "/" + strconv.Itoa(key.ID)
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
		ranking.add("Because you "+group.name+" "+firstName(detail.Title, detail.Name), key.Kind, suggestions.Results)
		found = true
	}
}

func (preferences *genrePreferences) recordGenres(kind media.Kind, genres []genre) {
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
