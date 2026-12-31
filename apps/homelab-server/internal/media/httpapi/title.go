package httpapi

import (
	"slices"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

type titlePage struct {
	titleCard
	Backdrop string       `json:"backdrop,omitempty"`
	Summary  string       `json:"summary"`
	Trailer  *screen.Link `json:"trailer,omitempty"`
	Cast     []castMember `json:"cast"`

	// Library is the main button. It is missing until the title can be played.
	Library *screen.Link   `json:"library,omitempty"`
	Status  *requestStatus `json:"status,omitempty"`
	Seasons *seasonList    `json:"seasons,omitempty"`
	Quality string         `json:"quality,omitempty"`
	Notice  string         `json:"notice,omitempty"`
	// Request is missing when there is nothing left to request.
	Request *orderForm `json:"request,omitempty"`
	Manage  *manage    `json:"manage,omitempty"`
	// Search is the path of a copiesPage, for people who may look for copies.
	Search string `json:"search,omitempty"`
}

type castMember struct {
	Name  string `json:"name"`
	Photo string `json:"photo,omitempty"`
}

// requestStatus says in one line how a request is getting on.
type requestStatus struct {
	addon.Component
	Progress *float64 `json:"progress,omitempty"`
}

type seasonList struct {
	Heading string      `json:"heading"`
	Rows    []seasonRow `json:"rows"`
}

type seasonRow struct {
	Number int    `json:"number"`
	Title  string `json:"title"`
	Detail string `json:"detail,omitempty"`
}

// orderForm makes or edits a request. The app posts {quality, seasons} to Path.
type orderForm struct {
	Title   string         `json:"title"`
	Button  string         `json:"button"`
	Path    string         `json:"path"`
	Quality qualityChoice  `json:"quality"`
	Seasons *seasonsChoice `json:"seasons,omitempty"`
}

// qualityChoice is only shown when it has options. Selected is posted either way.
type qualityChoice struct {
	Heading  string          `json:"heading"`
	Options  []qualityOption `json:"options"`
	Selected *int            `json:"selected,omitempty"`
}

type qualityOption struct {
	// Value is missing for the default.
	Value *int   `json:"value,omitempty"`
	Label string `json:"label"`
}

type seasonsChoice struct {
	Heading string `json:"heading"`
	// All is the label for choosing every season. It is empty when they must be chosen one by one.
	All      string      `json:"all,omitempty"`
	Options  []seasonRow `json:"options"`
	Selected []int       `json:"selected"`
}

type manage struct {
	Heading string          `json:"heading"`
	Edit    *orderForm      `json:"edit,omitempty"`
	Actions []screen.Action `json:"actions"`
}

func (v visit) card() (any, error) {
	id, err := v.titleID()
	if err != nil {
		return nil, err
	}
	title, err := v.Title(v.Context(), v.session, id)
	if err != nil {
		return nil, err
	}
	return presentTitle(title), nil
}

func (v visit) title() (any, error) {
	title, err := v.titleID()
	if err != nil {
		return nil, err
	}
	request := 0
	if value := v.URL.Query().Get("request"); value != "" {
		if request, err = strconv.Atoi(value); err != nil || request < 1 {
			return nil, media.ErrInvalid
		}
	}
	details, err := v.Details(v.Context(), v.session, title, request)
	if err != nil {
		return nil, err
	}
	page := presentDetails(details, v.Name())
	if library := v.products.Library(); library != nil && details.Link != "" {
		button := libraryButton(library.Name(), details.Link)
		page.Library = &button
	}
	// Nobody has asked for a title without a badge, so no searcher knows it.
	if v.searchable(title.Kind) && (details.Badge != nil || details.Request != nil) {
		page.Search = titlePath(title) + "/search"
	}
	return page, nil
}

func presentDetails(details media.TitleDetails, product string) titlePage {
	page := titlePage{
		titleCard: presentTitle(details.Title), Backdrop: details.Backdrop, Notice: details.Notice,
		Summary: details.Summary,
		Cast:    make([]castMember, 0, len(details.Cast)), Manage: presentManagement(details, product),
	}
	if genres := details.Genres[:min(len(details.Genres), 2)]; len(genres) > 0 {
		page.Summary += " · " + strings.Join(genres, ", ")
	}
	if details.Trailer != "" {
		page.Trailer = &screen.Link{Label: "Trailer", Symbol: "play.fill", URL: details.Trailer}
	}
	for _, member := range details.Cast {
		page.Cast = append(page.Cast, castMember{member.Name, member.Photo})
	}
	if details.Request != nil {
		page.Quality = details.QualityName
		// The button that plays it says that it is ready.
		if details.Request.Status != media.Ready {
			page.Status = presentStatus(*details.Request)
		}
	}
	if len(details.Requested) > 0 {
		page.Seasons = &seasonList{Heading: details.SeasonsHeading, Rows: seasonRows(details.Requested)}
	}
	if details.RequestLabel != "" {
		page.Request = requestForm(details)
	}
	return page
}

func presentStatus(request media.Request) *requestStatus {
	if request.Cover == nil {
		return nil
	}
	status := &requestStatus{Component: *presentBadge(request.Cover)}
	if request.Transfer != nil {
		status.Detail, status.Progress = transferDetail(*request.Transfer), request.Transfer.Fraction
	}
	if request.UltraHD {
		status.Label = "4K · " + status.Label
	}
	return status
}

// transferDetail reads like "64% · 12 min left".
func transferDetail(transfer media.Transfer) string {
	var parts []string
	if transfer.Fraction != nil {
		parts = append(parts, percent(*transfer.Fraction))
	}
	if transfer.Remaining > 0 {
		parts = append(parts, timeLeft(transfer.Remaining))
	}
	return strings.Join(parts, " · ")
}

func seasonRows(seasons []media.Season) []seasonRow {
	rows := make([]seasonRow, 0, len(seasons))
	for _, season := range seasons {
		row := seasonRow{Number: season.Number, Title: seasonName(season.Number)}
		if season.Name != "" && season.Number > 0 {
			row.Title = season.Name
		}
		if season.Episodes != nil {
			row.Detail = strconv.Itoa(*season.Episodes) + " episodes"
			if *season.Episodes == 1 {
				row.Detail = "1 episode"
			}
		}
		rows = append(rows, row)
	}
	return rows
}

func seasonName(number int) string {
	if number == 0 {
		return "Specials"
	}
	return "Season " + strconv.Itoa(number)
}

func requestForm(details media.TitleDetails) *orderForm {
	form := &orderForm{
		Title: details.RequestLabel, Button: "Request", Path: titlePath(details.TitleID) + "/request",
		Quality: qualityChoice{Heading: "Quality", Options: []qualityOption{}, Selected: details.RequestQuality},
	}
	if details.Request == nil && len(details.Qualities) > 0 {
		form.Quality.Options = qualityOptions(details)
	}
	if len(details.Remaining) > 0 {
		form.Seasons = &seasonsChoice{
			Heading: "Seasons", All: "All seasons", Options: seasonRows(details.Remaining), Selected: []int{},
		}
		if details.More {
			form.Seasons.Heading, form.Seasons.All = details.RequestLabel, ""
		}
	}
	return form
}

func qualityOptions(details media.TitleDetails) []qualityOption {
	options := []qualityOption{{Label: details.DefaultQuality}}
	for _, quality := range details.Qualities {
		options = append(options, qualityOption{Value: &quality.ID, Label: quality.Name})
	}
	return options
}

func presentManagement(details media.TitleDetails, product string) *manage {
	section := &manage{Heading: "Manage title", Actions: []screen.Action{}}
	if request := details.Request; request != nil {
		if details.CanEdit {
			section.Edit = editForm(details, *request)
		}
		if details.CanDeleteRequest {
			section.Actions = append(section.Actions, deleteAction(
				"Delete request", "Delete the selected request for "+details.Name+" from "+product+".",
				requestPath(request.ID)+"/delete",
			))
		}
	}
	if details.Record != nil {
		section.Actions = append(section.Actions, deleteAction(
			"Delete title and files",
			"Delete "+details.Name+", its downloaded files, its "+product+" record, and all requests for it.",
			titlePath(details.TitleID)+"/delete/"+strconv.Itoa(*details.Record),
		))
	}
	if section.Edit == nil && len(section.Actions) == 0 {
		return nil
	}
	return section
}

func deleteAction(label, message, path string) screen.Action {
	return screen.Action{Label: label, Destructive: true, Confirm: &screen.Confirm{
		Title: label, Message: message,
		Actions: []screen.Action{{Label: label, Destructive: true, Path: path}},
	}}
}

func editForm(details media.TitleDetails, request media.Request) *orderForm {
	form := &orderForm{
		Title: "Edit request", Button: "Save", Path: requestPath(request.ID),
		Quality: qualityChoice{Heading: "Quality profile", Options: []qualityOption{}, Selected: request.Quality},
	}
	if request.UltraHD {
		form.Title = "Edit 4K copy"
	}
	if len(details.Qualities) > 0 {
		form.Quality.Options = qualityOptions(details)
		unknown := request.Quality != nil && !slices.ContainsFunc(details.Qualities, func(quality media.Quality) bool {
			return quality.ID == *request.Quality
		})
		if unknown {
			form.Quality.Options = append(form.Quality.Options, qualityOption{request.Quality, "Current profile"})
		}
	}
	if details.Kind == media.Series {
		form.Seasons = &seasonsChoice{Heading: "Requested seasons", Options: []seasonRow{}, Selected: []int{}}
		for _, number := range details.EditableSeasons {
			form.Seasons.Options = append(form.Seasons.Options, seasonRow{Number: number, Title: seasonName(number)})
		}
		form.Seasons.Selected = append(form.Seasons.Selected, request.Seasons...)
	}
	return form
}

func (v visit) deleteTitle() (any, error) {
	title, err := v.titleID()
	if err != nil {
		return nil, err
	}
	record, err := v.number("rec")
	if err != nil {
		return nil, err
	}
	return nil, v.Delete(v.Context(), v.session, title, record)
}
