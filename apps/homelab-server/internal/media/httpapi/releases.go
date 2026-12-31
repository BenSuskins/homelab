package httpapi

import (
	"errors"
	"fmt"
	"slices"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

// releasesPage fills in while a search runs. The app follows Progress until it has no next.
type releasesPage struct {
	Title    string          `json:"title"`
	Progress screen.Progress `json:"progress"`
	Releases []copyRow       `json:"releases"`
	// Rejected holds the releases that the searcher wouldn't choose.
	Rejected *rejectedReleases `json:"rejected,omitempty"`
}

type rejectedReleases struct {
	Heading  string    `json:"heading"`
	Count    string    `json:"count"`
	Releases []copyRow `json:"releases"`
}

// shownReleases keeps the page readable. The searcher puts the best first.
const shownReleases = 100

func (h hunt) browse() (any, error) {
	target, err := h.target()
	if err != nil {
		return nil, err
	}
	if h.kind == media.Series && target.Season == nil && target.Episode == 0 {
		return nil, media.ErrInvalid
	}
	number := h.products.Releases().Start(h.Context(), h.Searcher, target)
	search := media.ReleaseSearch{Job: media.Job{Running: true}, Target: target}
	return presentReleases(number, search, h.Name()), nil
}

func (h hunt) releases() (any, error) {
	number, err := positive(h.PathValue("search"))
	if err != nil {
		return nil, err
	}
	search, err := h.products.Releases().Get(h.kind, number)
	if err != nil {
		return nil, stale(err)
	}
	return presentReleases(number, search, h.Name()), nil
}

func stale(err error) error {
	if errors.Is(err, media.ErrChanged) {
		return media.Refusal{Reason: err, Message: "These results are out of date. Search again."}
	}
	return err
}

func presentReleases(number int, search media.ReleaseSearch, product string) releasesPage {
	path := "media/releases/" + string(search.Target.Kind) + "/" + strconv.Itoa(number)
	page := releasesPage{Title: "Releases", Releases: []copyRow{}}
	switch count := len(search.Releases); {
	case search.Running:
		page.Progress = screen.Progress{
			Message: "Asking every source. This can take a minute or two.", Next: path, Wait: 2,
		}
	case search.Err != nil:
		page.Progress = screen.Progress{Message: product + " could not finish the search. Try again.", Tone: "negative"}
	case count == 0:
		page.Progress = screen.Progress{Message: "No releases were found.", Tone: "warning"}
	case count == 1:
		page.Progress = screen.Progress{Message: "1 release."}
	case count > shownReleases:
		page.Progress = screen.Progress{Message: fmt.Sprintf("The best %d of %d releases.", shownReleases, count)}
	default:
		page.Progress = screen.Progress{Message: strconv.Itoa(count) + " releases, best first."}
	}
	rejected := rejectedReleases{Heading: "Turned down"}
	for index, release := range search.Releases[:min(len(search.Releases), shownReleases)] {
		row := presentRelease(release, path+"/"+strconv.Itoa(index))
		if len(release.Rejections) > 0 {
			rejected.Releases = append(rejected.Releases, row)
		} else {
			page.Releases = append(page.Releases, row)
		}
	}
	if len(rejected.Releases) > 0 {
		rejected.Count = strconv.Itoa(len(rejected.Releases))
		page.Rejected = &rejected
	}
	return page
}

func presentRelease(release media.Release, path string) copyRow {
	facts := []string{counted(release.Days, "day") + " old"}
	if release.Seeders != nil {
		facts = append([]string{counted(*release.Seeders, "seeder")}, facts...)
	}
	row := copyRow{
		Title: qualityName(release.Quality), Aside: fileSize(release.Bytes), Name: release.Name,
		Detail: strings.Join(facts, " · "), Notes: release.Rejections,
	}
	if release.Source != "" {
		row.More = "From " + release.Source
	}
	row.Action = &screen.Action{Label: "Download", Symbol: "arrow.down.to.line", Path: path}
	switch {
	case !release.Downloadable:
		row.Action.Disabled = true
	case len(release.Rejections) > 0:
		row.Action.Path = ""
		row.Action.Confirm = &screen.Confirm{
			Title: "Download anyway?", Message: "This release was rejected: " + strings.Join(release.Rejections, ". ") + ".",
			Actions: []screen.Action{{Label: "Download anyway", Path: path}},
		}
	}
	return row
}

// qualityName turns "WEBDL-1080p" into "Web 1080p".
func qualityName(quality string) string {
	if quality == "" {
		return "Unknown quality"
	}
	source, size, _ := strings.Cut(quality, "-")
	if source == "WEBDL" {
		source = "Web"
	}
	return strings.TrimSpace(source + " " + size)
}

func counted(count int, noun string) string {
	if count == 1 {
		return "1 " + noun
	}
	return strconv.Itoa(count) + " " + noun + "s"
}

func (h hunt) release() (search, index int, err error) {
	if search, err = positive(h.PathValue("search")); err != nil {
		return 0, 0, err
	}
	if index, err = strconv.Atoi(h.PathValue("release")); err != nil {
		return 0, 0, media.ErrInvalid
	}
	return search, index, nil
}

func (h hunt) grab() (any, error) {
	search, index, err := h.release()
	if err != nil {
		return nil, err
	}
	if err := h.products.Releases().Grab(h.Context(), h.Searcher, h.kind, search, index); err != nil {
		return nil, stale(err)
	}
	return h.grabbed()
}

func (h hunt) grabbed() (any, error) {
	search, index, err := h.release()
	if err != nil {
		return nil, err
	}
	job, err := h.products.Releases().Grabbed(h.kind, search, index)
	if err != nil {
		return nil, stale(err)
	}
	return presentGrab(job, fmt.Sprintf("media/releases/%s/%d/%d", h.kind, search, index)), nil
}

func presentGrab(job media.Job, path string) screen.Progress {
	switch {
	case job.Running:
		return screen.Progress{Message: "Fetching the release…", Next: path, Wait: 1}
	case errors.Is(job.Err, media.ErrChanged):
		return screen.Progress{Message: "This release has expired. Search again.", Tone: "negative"}
	case job.Err != nil:
		return screen.Progress{Message: "The release could not be fetched. Try it again, or pick another.", Tone: "negative"}
	default:
		return screen.Progress{Message: "Sent for download.", Tone: "positive"}
	}
}

func presentDelivery(kind media.Kind, delivery media.Delivery, product string) copyRow {
	const label = "Block and search again"
	row := copyRow{
		Title: media.ReadableName(delivery.Release), Name: delivery.Release, Detail: "In the queue", Notes: delivery.Problems,
	}
	if delivery.Progress != nil {
		row.Detail = strconv.Itoa(int(*delivery.Progress*100)) + "% downloaded"
	}
	if delivery.Stuck {
		row.Detail = "Couldn’t be added to the library"
	}
	if !delivery.Matched {
		row.Notes = append(slices.Clone(row.Notes), product+" doesn't know which title this is. Import it there.")
		return row
	}
	row.Action = &screen.Action{Label: "Block", Symbol: "nosign", Confirm: &screen.Confirm{
		Title:   label + "?",
		Message: "This deletes the download, never uses this release again, and looks for another one.",
		Actions: []screen.Action{{
			Label: label, Destructive: true,
			Path: "media/deliveries/" + string(kind) + "/" + strconv.Itoa(delivery.ID) + "/replace",
		}},
	}}
	return row
}

func (h hunt) replace() (any, error) {
	delivery, err := positive(h.PathValue("delivery"))
	if err != nil {
		return nil, err
	}
	search, err := h.Replace(h.Context(), delivery)
	if err != nil {
		return nil, err
	}
	return h.presentProgress(search, media.SearchProgress{Running: true}), nil
}
