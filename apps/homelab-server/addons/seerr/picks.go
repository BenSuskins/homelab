package seerr

import (
	"net/http"
	"strconv"

	"github.com/BenSuskins/homelab/apps/homelab-server/addons/plex"
)

// Supplementary lookups may fail independently. Forward a rotated session
// cookie but never write a partial HTTP response for a missing shelf.
type optionalResponse struct{ http.ResponseWriter }

func (optionalResponse) WriteHeader(int)                {}
func (optionalResponse) Write(data []byte) (int, error) { return len(data), nil }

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

func (provider client) picks(response http.ResponseWriter, request *http.Request) {
	var viewer account
	if !provider.call(response, request, "GET", "auth/me", nil, &viewer) {
		return
	}
	optional := optionalResponse{response}
	ranking := ranking{excluded: map[identity]bool{}}
	watched, requested := source{name: "watched"}, source{name: "requested"}
	for _, item := range plex.History(provider.Connection, request) {
		key := identity{item.Type, item.ID}
		watched.seeds = append(watched.seeds, key)
		ranking.excluded[key] = true
	}
	var page struct{ Results []mediaRequest }
	path := "request?take=100&skip=0&filter=all&mediaType=all&sort=added&sortDirection=desc&requestedBy=" + strconv.Itoa(
		viewer.ID,
	)
	if provider.call(optional, request, "GET", path, nil, &page) {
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
	}
	used := map[identity]bool{}
	counts := map[string]map[int]int{"movie": {}, "tv": {}}
	names := map[string]map[int]string{"movie": {}, "tv": {}}
	best := map[string]int{}
	for _, group := range []source{watched, requested} {
		attempts, found := 0, false
		for _, key := range group.seeds {
			if attempts >= 3 || request.Context().Err() != nil {
				break
			}
			if used[key] || counts[key.Kind] == nil || key.ID <= 0 {
				continue
			}
			used[key] = true
			attempts++
			route := key.Kind + "/" + strconv.Itoa(key.ID)
			var detail struct {
				Title, Name string
				Genres      []genre
			}
			if !provider.call(optional, request, "GET", route, nil, &detail) {
				continue
			}
			for _, genre := range detail.Genres {
				if genre.ID <= 0 {
					continue
				}
				scores := counts[key.Kind]
				scores[genre.ID]++
				names[key.Kind][genre.ID] = genre.Name
				if scores[genre.ID] > scores[best[key.Kind]] {
					best[key.Kind] = genre.ID
				}
			}
			if found {
				continue
			}
			var suggestions catalogPage
			if !provider.call(optional, request, "GET", route+"/recommendations?page=1", nil, &suggestions) ||
				len(suggestions.Results) == 0 {
				continue
			}
			if detail.Title == "" {
				detail.Title = detail.Name
			}
			ranking.add(group.name, "Because you "+group.name+" "+detail.Title, key.Kind, suggestions.Results)
			found = true
		}
	}
	for _, kind := range []string{"movie", "tv"} {
		id := best[kind]
		if id == 0 {
			continue
		}
		path, label := "movies", "Movies"
		if kind == "tv" {
			path, label = "tv", "TV"
		}
		var suggestions catalogPage
		if provider.call(
			optional,
			request,
			"GET",
			"discover/"+path+"/genre/"+strconv.Itoa(id)+"?page=1",
			nil,
			&suggestions,
		) {
			ranking.add(kind, "More "+names[kind][id]+" · "+label, kind, suggestions.Results)
		}
	}
	send(response, ranking.shelves())
}
