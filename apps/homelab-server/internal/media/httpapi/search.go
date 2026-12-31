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
	Heading string         `json:"heading"`
	Notice  string         `json:"notice,omitempty"`
	Target  *copyRow       `json:"target,omitempty"`
	Seasons []searchSeason `json:"seasons"`
	// Downloads are the releases on their way.
	Downloads []copyRow `json:"downloads"`
}

// copyRow is something to look for or download, with the button that does it.
type copyRow struct {
	Title  string `json:"title"`
	Detail string `json:"detail,omitempty"`
	// Notes warn about a release.
	Notes  []string       `json:"notes,omitempty"`
	Action *screen.Action `json:"action,omitempty"`
	// Browse opens a releasesPage. The app posts to its path.
	Browse *screen.Action `json:"browse,omitempty"`
}

// searchSeason opens a searchSeasonPage.
type searchSeason struct {
	Title  string `json:"title"`
	Detail string `json:"detail"`
	Path   string `json:"path"`
}

type searchSeasonPage struct {
	Title    string       `json:"title"`
	Notice   string       `json:"notice,omitempty"`
	Target   copyRow      `json:"target"`
	Episodes []copyRow    `json:"episodes"`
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
	page := copiesPage{Heading: "Find a copy", Seasons: []searchSeason{}, Downloads: []copyRow{}}
	if holding == nil {
		page.Notice = product + " doesn't have this title yet. Request it first."
		return page
	}
	target := media.Target{Kind: kind, Record: holding.Record}
	if kind == media.Movie {
		page.Target = &copyRow{Title: "Not downloaded yet", Action: searchAction(target, true), Browse: browseAction(target)}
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
		detail := episodesDownloaded(season.Downloaded, season.Aired)
		if season.Monitored {
			aired, downloaded = aired+season.Aired, downloaded+season.Downloaded
		} else {
			detail = notMonitored
		}
		path := targetPath(media.Target{Kind: kind, Record: holding.Record, Season: &number})
		page.Seasons = append(page.Seasons, searchSeason{Title: seasonName(number), Detail: detail, Path: path})
	}
	page.Target = &copyRow{
		Title: "Whole series", Detail: episodesDownloaded(downloaded, aired),
		Action: searchAction(target, holding.Monitored),
	}
	return page
}

const notMonitored = "Not monitored"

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
		Title: seasonName(*target.Season), Episodes: make([]copyRow, 0, len(holding.Episodes)),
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
		Title: "Whole season", Detail: episodesDownloaded(downloaded, max(aired, downloaded)),
		Action: searchAction(target, holding.Monitored),
	}
	if aired > 0 {
		page.Target.Browse = browseAction(target)
	}
	return page
}

func presentEpisode(season media.Target, episode media.Episode, now time.Time) copyRow {
	row := copyRow{Title: strconv.Itoa(episode.Number) + ". " + episode.Name}
	switch {
	case episode.Downloaded:
		row.Detail = "Downloaded"
	case episode.Airs.IsZero():
		row.Detail = "No air date yet"
	case !episode.Aired(now):
		row.Detail = "Airs " + episode.Airs.Format("2 January 2006")
	default:
		row.Detail = "Missing"
	}
	if !episode.Monitored {
		row.Detail += " · not monitored"
	}
	if episode.Downloaded || episode.Aired(now) {
		target := media.Target{Kind: season.Kind, Record: season.Record, Episode: episode.ID}
		row.Action, row.Browse = searchAction(target, true), browseAction(target)
	}
	return row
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
