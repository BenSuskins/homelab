// Package httpapi offers media to the app. It decides the wording, the controls and the
// routes behind them, so that the app only draws what it receives.
package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

const (
	normalSpeeds      = "normal"
	alternativeSpeeds = "alternative"
	bytesPerKiB       = 1024
	// extrasTimeout stops slow speed limits and library readings from holding up the queue.
	extrasTimeout = 3 * time.Second
)

type downloads struct {
	media     *media.Downloads
	catalogue media.Catalogue
	products  *media.Products
}

func downloadRoutes(products *media.Products) []addon.Operation {
	handle := func(serve func(downloads, http.ResponseWriter, *http.Request)) http.HandlerFunc {
		return func(response http.ResponseWriter, request *http.Request) {
			service := products.Downloads()
			if service == nil {
				missing(response, "downloads")
				return
			}
			serve(downloads{service, products.Catalogue(), products}, response, request)
		}
	}
	const base = "/v1/media/downloads"
	return []addon.Operation{
		{Pattern: "GET " + base, Audience: addon.Members, Handle: handle(downloads.page)},
		{Pattern: "POST " + base + "/all/{action}", Audience: addon.Members, Handle: handle(downloads.changeAll)},
		{Pattern: "POST " + base + "/items/{id}/{action}", Audience: addon.Members, Handle: handle(downloads.change)},
		{Pattern: "POST " + base + "/speeds/{mode}", Audience: addon.Members, Handle: handle(downloads.changeMode)},
		{Pattern: "POST " + base + "/speeds/{mode}/{direction}", Audience: addon.Members, Handle: handle(downloads.changeSpeed)},
	}
}

type downloadsPage struct {
	// Actions change the whole queue.
	Actions []screen.Action `json:"actions"`
	// Stuck is only for administrators. It is missing when everything was added to the library.
	Stuck    *stuckSection    `json:"stuck,omitempty"`
	Active   downloadSection  `json:"active"`
	Finished *downloadSection `json:"finished,omitempty"`
	Speeds   *speedControls   `json:"speeds,omitempty"`
	// Notice stands in for the speed controls when they can't be read.
	Notice string       `json:"notice,omitempty"`
	Empty  screen.Empty `json:"empty"`
}

// downloadSection has a Count for a section that opens as a page of its own.
type downloadSection struct {
	Heading string        `json:"heading"`
	Count   string        `json:"count,omitempty"`
	Items   []downloadRow `json:"items"`
}

// stuckSection lists finished downloads that couldn't be added to the library.
type stuckSection struct {
	Notice string    `json:"notice,omitempty"`
	Rows   []copyRow `json:"rows"`
}

type speedControls struct {
	Title  string               `json:"title"`
	Detail string               `json:"detail"`
	Mode   screen.Toggle        `json:"mode"`
	Limits []screen.NumberField `json:"limits"`
}

type downloadRow struct {
	ID     string `json:"id"`
	Title  string `json:"title"`
	Detail string `json:"detail"`
	// More holds lines that the app shows once the row is tapped.
	More     []string        `json:"more"`
	Progress float64         `json:"progress"`
	Tone     string          `json:"tone"`
	Actions  []screen.Action `json:"actions"`
}

func (d downloads) page(response http.ResponseWriter, request *http.Request) {
	items, err := d.media.List(request.Context())
	if err != nil {
		d.fail(response, err)
		return
	}
	page := downloadsPage{
		Actions: queueActions(items),
		Active:  downloadSection{Heading: "Downloading", Items: []downloadRow{}},
		Empty: screen.Empty{
			Title:   "Nothing downloading",
			Message: "Titles appear here while they download.",
			Symbol:  "arrow.down.circle",
		},
	}
	ctx, cancel := context.WithTimeout(request.Context(), extrasTimeout)
	defer cancel()
	var stuck sync.WaitGroup
	stuck.Go(func() { page.Stuck = stuckDownloads(ctx, d.products) })
	page.fill(items, d.notes(ctx, response, request))
	if speeds, err := d.media.Speeds(ctx); err != nil {
		page.Notice = "Speed limits unavailable. Pull to refresh."
	} else {
		page.Speeds = presentSpeeds(speeds)
	}
	stuck.Wait()
	write(response, http.StatusOK, page)
}

func (p *downloadsPage) fill(items []media.Download, notes map[string]string) {
	finished := downloadSection{Heading: "Finished"}
	for _, item := range items {
		row := present(item, notes[strings.ToLower(item.ID)])
		if item.Progress < 1 {
			p.Active.Items = append(p.Active.Items, row)
		} else {
			finished.Items = append(finished.Items, row)
		}
	}
	if len(finished.Items) > 0 {
		finished.Count = strconv.Itoa(len(finished.Items))
		p.Finished = &finished
	}
}

func stuckDownloads(ctx context.Context, products *media.Products) *stuckSection {
	if !addon.IsAdministrator(ctx) {
		return nil
	}
	section := &stuckSection{Rows: []copyRow{}}
	var unread []string
	for _, kind := range []media.Kind{media.Movie, media.Series} {
		searcher := products.Searcher(kind)
		if searcher == nil {
			continue
		}
		deliveries, err := searcher.Deliveries(ctx, 0)
		if err != nil {
			unread = append(unread, searcher.Name())
			continue
		}
		for _, delivery := range deliveries {
			if delivery.Stuck {
				section.Rows = append(section.Rows, presentDelivery(kind, delivery, searcher.Name()))
			}
		}
	}
	if len(unread) > 0 {
		section.Notice = "Could not check " + strings.Join(unread, " or ") + "."
	}
	if section.Notice == "" && len(section.Rows) == 0 {
		return nil
	}
	return section
}

// notes is empty when the person isn't signed in to the catalogue, or when it is unavailable.
func (d downloads) notes(ctx context.Context, response http.ResponseWriter, request *http.Request) map[string]string {
	session := &media.Session{Token: request.Header.Get(sessionHeader)}
	if d.catalogue == nil || session.Token == "" {
		return nil
	}
	notes, err := d.catalogue.Imports(ctx, session)
	response.Header().Set(sessionHeader, session.Token)
	if err != nil {
		slog.WarnContext(ctx, "library readings for downloads unavailable")
		return nil
	}
	return notes
}

func queueActions(items []media.Download) []screen.Action {
	running, stopped := false, false
	for _, item := range items {
		running = running || !item.Stopped
		stopped = stopped || item.Stopped
	}
	return []screen.Action{
		queueAction("Pause all", "pause.fill", media.Pause, running,
			"Pause every download on this server, including uploads and seeds."),
		queueAction("Resume all", "play.fill", media.Resume, stopped,
			"Resume every download on this server, including manually paused ones."),
	}
}

func queueAction(label, symbol string, action media.DownloadAction, enabled bool, message string) screen.Action {
	return screen.Action{
		Label: label, Symbol: symbol, Disabled: !enabled,
		Confirm: &screen.Confirm{
			Title: "Change the whole queue?", Message: message,
			Actions: []screen.Action{{Label: label, Path: "media/downloads/all/" + string(action)}},
		},
	}
}

// present takes a note on how the download is getting on in the library, where there is one.
func present(item media.Download, note string) downloadRow {
	row := downloadRow{
		ID: item.ID, Title: media.ReadableName(item.Name), Detail: progressDetail(item),
		More: []string{transferFacts(item), item.Name}, Progress: item.Progress, Tone: "accent",
		Actions: itemActions(item),
	}
	if note != "" {
		row.More = append([]string{"Library: " + note}, row.More...)
	}
	switch {
	case item.RetryLabel() != "":
		row.Tone = "warning"
	case item.Progress >= 1:
		row.Tone = "positive"
	}
	return row
}

func itemActions(item media.Download) []screen.Action {
	path := func(action media.DownloadAction) string {
		return "media/downloads/items/" + item.ID + "/" + string(action)
	}
	toggle := screen.Action{Label: "Pause", Path: path(media.Pause)}
	if item.Stopped {
		toggle = screen.Action{Label: "Resume", Path: path(media.Resume)}
	}
	actions := []screen.Action{toggle}
	if label := item.RetryLabel(); label != "" {
		actions = append(actions, screen.Action{Label: label, Path: path(media.Retry)})
	}
	deleteFiles := screen.Action{
		Label: "Remove and delete files…", Destructive: true,
		Confirm: &screen.Confirm{
			Title:   "Permanently delete files?",
			Message: "Remove " + item.Name + " and its downloaded files from the server. This cannot be undone.",
			Actions: []screen.Action{{Label: "Delete files", Destructive: true, Path: path(media.RemoveWithFiles)}},
		},
	}
	return append(actions, screen.Action{
		Label: "Remove…", Destructive: true,
		Confirm: &screen.Confirm{
			Title: "Remove download?", Message: item.Name,
			Actions: []screen.Action{
				{Label: "Remove and keep files", Destructive: true, Path: path(media.Remove)},
				deleteFiles,
			},
		},
	})
}

func presentSpeeds(speeds media.Speeds) *speedControls {
	mode, other := normalSpeeds, alternativeSpeeds
	detail, heading := "Normal", "Normal mode"
	if speeds.Alternative {
		mode, other = other, mode
		detail, heading = "Turtle mode", "Turtle mode"
	}
	field := func(label string, direction media.Direction, bytes int) screen.NumberField {
		maximum := speeds.Maximum / bytesPerKiB
		return screen.NumberField{
			Label: label, Value: speed(bytes), Title: label + " limit", Heading: heading,
			Detail: "Current limit · " + speed(bytes), Prompt: "New limit", Unit: "KiB/s",
			Note:    "Applies to the entire server. Enter 0 for unlimited.",
			Invalid: "Enter a whole number from 0 to " + strconv.Itoa(maximum) + ".",
			Maximum: maximum,
			Path:    "media/downloads/speeds/" + mode + "/" + string(direction),
		}
	}
	return &speedControls{
		Title: "Speed limits", Detail: detail,
		Mode: screen.Toggle{
			Label: "Turtle mode", Symbol: "tortoise.fill", Detail: "Uses the slower second set of limits.", On: speeds.Alternative,
			Path: "media/downloads/speeds/" + other,
		},
		Limits: []screen.NumberField{
			field("Download", media.Incoming, speeds.Download),
			field("Upload", media.Outgoing, speeds.Upload),
		},
	}
}

func (d downloads) change(response http.ResponseWriter, request *http.Request) {
	action := media.DownloadAction(request.PathValue("action"))
	d.finish(response, d.media.Apply(request.Context(), action, request.PathValue("id")))
}

func (d downloads) changeAll(response http.ResponseWriter, request *http.Request) {
	action := media.DownloadAction(request.PathValue("action"))
	d.finish(response, d.media.ApplyToAll(request.Context(), action))
}

func (d downloads) changeMode(response http.ResponseWriter, request *http.Request) {
	alternative, err := readMode(request)
	if err == nil {
		err = d.media.UseAlternativeSpeeds(request.Context(), alternative)
	}
	d.finish(response, err)
}

func (d downloads) changeSpeed(response http.ResponseWriter, request *http.Request) {
	alternative, err := readMode(request)
	if err != nil {
		d.fail(response, err)
		return
	}
	var input struct {
		Value *int `json:"value"`
	}
	decoder := json.NewDecoder(io.LimitReader(request.Body, 1<<10))
	// The upper bound also keeps the conversion to bytes from overflowing.
	if decoder.Decode(&input) != nil || input.Value == nil || *input.Value > 1<<30 {
		d.fail(response, media.ErrInvalid)
		return
	}
	direction := media.Direction(request.PathValue("direction"))
	d.finish(response, d.media.SetSpeed(request.Context(), alternative, direction, *input.Value*bytesPerKiB))
}

func readMode(request *http.Request) (bool, error) {
	switch request.PathValue("mode") {
	case normalSpeeds:
		return false, nil
	case alternativeSpeeds:
		return true, nil
	default:
		return false, media.ErrInvalid
	}
}

func (d downloads) finish(response http.ResponseWriter, err error) {
	if err != nil {
		d.fail(response, err)
		return
	}
	response.WriteHeader(http.StatusNoContent)
}

func (d downloads) fail(response http.ResponseWriter, err error) {
	status, message := http.StatusBadGateway, d.media.Name()+" is unavailable. Pull to refresh before trying again."
	switch {
	case errors.Is(err, media.ErrInvalid):
		status, message = http.StatusBadRequest, "That is no longer possible. Pull to refresh."
	case errors.Is(err, media.ErrSpeedModeChanged):
		status, message = http.StatusConflict, "Speed mode changed. Check the current limits and try again."
	}
	write(response, status, screen.Failure{Message: message})
}

func write(response http.ResponseWriter, status int, value any) {
	response.Header().Set("Content-Type", "application/json")
	response.WriteHeader(status)
	if err := json.NewEncoder(response).Encode(value); err != nil {
		slog.Error("write media response failed")
	}
}
