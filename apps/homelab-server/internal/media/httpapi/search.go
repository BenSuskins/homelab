package httpapi

import (
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

// copiesPage is the part of a title page that finds copies. The app loads it after the
// rest, so a slow searcher doesn't hold the title page up.
type copiesPage struct {
	// Label opens the page from the title's own, with the target's title beside it.
	Label  string `json:"label"`
	Notice string `json:"notice,omitempty"`
	// Target is missing when the searcher doesn't have the title.
	Target *copyRow `json:"target,omitempty"`
	// Seasons is empty for a film. The app shows them on the title's page.
	SeasonsHeading string         `json:"seasonsHeading"`
	Seasons        []searchSeason `json:"seasons"`
	// Downloads are the releases on their way.
	DownloadsHeading string    `json:"downloadsHeading"`
	Downloads        []copyRow `json:"downloads"`
}

// copyRow is something to look for or download, with the button that does it.
type copyRow struct {
	Title string `json:"title"`
	// Aside follows the title, in lighter text.
	Aside  string `json:"aside,omitempty"`
	Detail string `json:"detail,omitempty"`
	// Name is the release's own name. The app cuts it short until the row is tapped, and then
	// adds More.
	Name string `json:"name,omitempty"`
	More string `json:"more,omitempty"`
	// Notes warn about a release.
	Notes  []string       `json:"notes,omitempty"`
	Action *screen.Action `json:"action,omitempty"`
	// Browse opens a releasesPage. The app posts to its path.
	Browse *screen.Action `json:"browse,omitempty"`
}

// searchSeason opens a searchSeasonPage.
type searchSeason struct {
	Title string   `json:"title"`
	State rowState `json:"state"`
	Path  string   `json:"path"`
}

// rowState ends a row with a symbol or, without one, with the label.
type rowState struct {
	Label  string `json:"label"`
	Symbol string `json:"symbol,omitempty"`
	Tone   string `json:"tone,omitempty"`
}

// episodeRow offers its actions once it is tapped.
type episodeRow struct {
	Number string         `json:"number"`
	Title  string         `json:"title"`
	State  rowState       `json:"state"`
	Action *screen.Action `json:"action,omitempty"`
	Browse *screen.Action `json:"browse,omitempty"`
}

type searchSeasonPage struct {
	Title    string       `json:"title"`
	Notice   string       `json:"notice,omitempty"`
	Target   copyRow      `json:"target"`
	Episodes []episodeRow `json:"episodes"`
	Empty    screen.Empty `json:"empty"`
}

// hunt is one administrator's call to a searcher.
type hunt struct {
	*http.Request
	media.Searcher
	kind     media.Kind
	products *media.Products
}

func searchRoutes(products *media.Products) []addon.Operation {
	routes := map[string]func(hunt) (any, error){
		"GET search/{kind}/{record}/seasons/{season}":    hunt.season,
		"POST search/{kind}/{record}":                    hunt.start,
		"POST search/{kind}/{record}/seasons/{season}":   hunt.start,
		"POST search/{kind}/{record}/episodes/{episode}": hunt.start,
		"GET search/{kind}/progress/{search}":            hunt.progress,

		"POST search/{kind}/{record}/releases":                    hunt.browse,
		"POST search/{kind}/{record}/seasons/{season}/releases":   hunt.browse,
		"POST search/{kind}/{record}/episodes/{episode}/releases": hunt.browse,
		"GET releases/{kind}/{search}":                            hunt.releases,
		"POST releases/{kind}/{search}/{release}":                 hunt.grab,
		"GET releases/{kind}/{search}/{release}":                  hunt.grabbed,
		"POST deliveries/{kind}/{delivery}/replace":               hunt.replace,
	}
	operations := make([]addon.Operation, 0, len(routes)+1)
	for pattern, show := range routes {
		method, path, _ := strings.Cut(pattern, " ")
		operations = append(operations, addon.Operation{
			Pattern: method + " /v1/media/" + path, Audience: addon.Administrators, Handle: hunting(products, show),
		})
	}
	return append(operations, addon.Operation{
		Pattern: "GET /v1/media/titles/{kind}/{id}/search", Audience: addon.Administrators,
		Handle: visiting(products, visit.copies),
	})
}

func hunting(products *media.Products, show func(hunt) (any, error)) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		kind := media.Kind(request.PathValue("kind"))
		searcher := products.Searcher(kind)
		if searcher == nil {
			missing(response, "searches for this")
			return
		}
		value, err := show(hunt{request, searcher, kind, products})
		if err != nil {
			refuse(response, searcher.Name(), err)
			return
		}
		write(response, http.StatusOK, value)
	}
}

// searchable reports whether this person can look for copies of this kind of title.
func (v visit) searchable(kind media.Kind) bool {
	return v.products.Searcher(kind) != nil && addon.IsAdministrator(v.Context())
}

func (v visit) copies() (any, error) {
	wanted, err := v.titleID()
	if err != nil {
		return nil, err
	}
	searcher := v.products.Searcher(wanted.Kind)
	if searcher == nil {
		return nil, media.Refusal{Reason: media.ErrInvalid, Message: "This server does not offer searches for this."}
	}
	title, err := v.Title(v.Context(), v.session, wanted)
	if err != nil {
		return nil, err
	}
	holding, err := searcher.Find(v.Context(), title)
	var deliveries []media.Delivery
	if err == nil && holding != nil {
		deliveries, err = searcher.Deliveries(v.Context(), holding.Record)
	}
	if err != nil {
		return nil, media.Refusal{
			Reason: media.ErrUnavailable, Message: searcher.Name() + " is unavailable. Try again shortly.",
		}
	}
	page := presentSearch(wanted.Kind, holding, searcher.Name())
	for _, delivery := range deliveries {
		page.Downloads = append(page.Downloads, presentDelivery(wanted.Kind, delivery, searcher.Name()))
	}
	return page, nil
}

func presentSearch(kind media.Kind, holding *media.Holding, product string) copiesPage {
	page := copiesPage{
		Label: "Find a copy", SeasonsHeading: "Seasons", Seasons: []searchSeason{},
		DownloadsHeading: "On its way", Downloads: []copyRow{},
	}
	if holding == nil {
		page.Notice = product + " doesn't have this title yet. Request it first."
		return page
	}
	target := media.Target{Kind: kind, Record: holding.Record}
	if kind == media.Movie {
		page.Target = &copyRow{Title: "Not downloaded yet", Action: searchAction(target, true), Browse: browseAction(target)}
		page.Target.Action.Label = "Search automatically"
		if holding.Downloaded {
			page.Target.Title, page.Target.Action.Label = "Downloaded", "Look for a better copy"
		}
		return page
	}
	if !holding.Monitored {
		page.Notice = product + " doesn't monitor this series, so it only searches for single episodes."
	}
	aired, downloaded := 0, 0
	for _, season := range holding.Seasons {
		number := season.Number
		if season.Monitored {
			aired, downloaded = aired+season.Aired, downloaded+season.Downloaded
		}
		path := targetPath(media.Target{Kind: kind, Record: holding.Record, Season: &number})
		page.Seasons = append(page.Seasons, searchSeason{seasonName(number), seasonState(season), path})
	}
	page.Label = "Whole series"
	page.Target = &copyRow{
		Title: episodesDownloaded(downloaded, aired), Action: searchAction(target, holding.Monitored),
	}
	page.Target.Action.Label = "Search automatically"
	return page
}

func seasonState(season media.HeldSeason) rowState {
	switch {
	case !season.Monitored:
		return rowState{Label: "Not monitored"}
	case season.Aired == 0:
		return rowState{Label: "No episodes yet"}
	case season.Downloaded >= season.Aired:
		return downloadedState
	default:
		return rowState{Label: strconv.Itoa(season.Downloaded) + " of " + strconv.Itoa(season.Aired)}
	}
}

var downloadedState = rowState{Label: "Downloaded", Symbol: "checkmark", Tone: "positive"}

func episodesDownloaded(downloaded, aired int) string {
	if aired == 0 {
		return "No episodes yet"
	}
	return strconv.Itoa(downloaded) + " of " + strconv.Itoa(aired) + " episodes downloaded"
}

func targetPath(target media.Target) string {
	path := "media/search/" + string(target.Kind) + "/" + strconv.Itoa(target.Record)
	switch {
	case target.Episode != 0:
		return path + "/episodes/" + strconv.Itoa(target.Episode)
	case target.Season != nil:
		return path + "/seasons/" + strconv.Itoa(*target.Season)
	default:
		return path
	}
}

func searchAction(target media.Target, enabled bool) *screen.Action {
	return &screen.Action{Label: "Search", Symbol: "magnifyingglass", Path: targetPath(target), Disabled: !enabled}
}

func browseAction(target media.Target) *screen.Action {
	return &screen.Action{Label: "Choose a release", Symbol: "list.bullet", Path: targetPath(target) + "/releases"}
}

// target reads the path that targetPath wrote.
func (h hunt) target() (media.Target, error) {
	target := media.Target{Kind: h.kind}
	var err error
	if target.Record, err = positive(h.PathValue("record")); err != nil {
		return target, err
	}
	if value := h.PathValue("season"); value != "" {
		season, err := strconv.Atoi(value)
		if err != nil || season < 0 {
			return target, media.ErrInvalid
		}
		target.Season = &season
	}
	if value := h.PathValue("episode"); value != "" {
		target.Episode, err = positive(value)
	}
	return target, err
}

func (h hunt) season() (any, error) {
	target, err := h.target()
	if err != nil {
		return nil, err
	}
	holding, err := h.Season(h.Context(), target.Record, *target.Season)
	if err != nil {
		return nil, err
	}
	return presentSeason(target, holding, h.Name(), time.Now()), nil
}

func presentSeason(target media.Target, holding media.SeasonHolding, product string, now time.Time) searchSeasonPage {
	page := searchSeasonPage{
		Title: seasonName(*target.Season), Episodes: make([]episodeRow, 0, len(holding.Episodes)),
		Empty: screen.Empty{Title: "No episodes yet", Message: "Pull down to refresh.", Symbol: "tv"},
	}
	if !holding.Monitored && len(holding.Episodes) > 0 {
		page.Notice = product + " doesn't monitor this season, so it only searches for single episodes."
	}
	aired, downloaded := 0, 0
	for _, episode := range holding.Episodes {
		if episode.Aired(now) {
			aired++
		}
		if episode.Downloaded {
			downloaded++
		}
		page.Episodes = append(page.Episodes, presentEpisode(target, episode, now))
	}
	page.Target = copyRow{
		Title:  episodesDownloaded(downloaded, max(aired, downloaded)),
		Action: searchAction(target, holding.Monitored),
	}
	if aired > 0 {
		page.Target.Browse = browseAction(target)
	}
	return page
}

func presentEpisode(season media.Target, episode media.Episode, now time.Time) episodeRow {
	row := episodeRow{
		Number: strconv.Itoa(episode.Number), Title: episode.Name, State: episodeState(episode, now),
	}
	if episode.Downloaded || episode.Aired(now) {
		target := media.Target{Kind: season.Kind, Record: season.Record, Episode: episode.ID}
		row.Action, row.Browse = searchAction(target, true), browseAction(target)
	}
	return row
}

func episodeState(episode media.Episode, now time.Time) rowState {
	switch {
	case episode.Downloaded:
		return downloadedState
	case episode.Airs.IsZero():
		return rowState{Label: "No date yet"}
	case !episode.Aired(now):
		return rowState{Label: shortDate(episode.Airs, now)}
	case !episode.Monitored:
		return rowState{Label: "Not monitored"}
	default:
		return rowState{Label: "Missing", Tone: "warning"}
	}
}

func (h hunt) start() (any, error) {
	target, err := h.target()
	if err != nil {
		return nil, err
	}
	search, err := h.Search(h.Context(), target)
	if err != nil {
		return nil, err
	}
	return h.presentProgress(search, media.SearchProgress{Running: true}), nil
}

func (h hunt) progress() (any, error) {
	search, err := positive(h.PathValue("search"))
	if err != nil {
		return nil, err
	}
	progress, err := h.Progress(h.Context(), search)
	if err != nil {
		return nil, err
	}
	return h.presentProgress(search, progress), nil
}

func (h hunt) presentProgress(search int, progress media.SearchProgress) screen.Progress {
	switch {
	case progress.Running:
		return screen.Progress{
			Message: "Searching…", Wait: 2,
			Next: "media/search/" + string(h.kind) + "/progress/" + strconv.Itoa(search),
		}
	case progress.Failed:
		return screen.Progress{Message: "The search failed. Check " + h.Name() + ".", Tone: "negative"}
	case progress.Found == nil:
		return screen.Progress{Message: "The search finished."}
	case *progress.Found == 0:
		return screen.Progress{Message: "Nothing suitable was found.", Tone: "warning"}
	case *progress.Found == 1:
		return screen.Progress{Message: "Found a release and sent it for download.", Tone: "positive"}
	default:
		found := strconv.Itoa(*progress.Found)
		return screen.Progress{Message: "Found " + found + " releases and sent them for download.", Tone: "positive"}
	}
}
