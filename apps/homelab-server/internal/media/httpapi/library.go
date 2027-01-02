package httpapi

import (
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

type library struct {
	media media.Library
	// matches means that a catalogue can say which title an arrival belongs to.
	matches bool
}

func libraryRoutes(products *media.Products) []addon.Operation {
	handle := func(serve func(library, http.ResponseWriter, *http.Request)) http.HandlerFunc {
		return func(response http.ResponseWriter, request *http.Request) {
			port := products.Library()
			if port == nil {
				missing(response, "a library")
				return
			}
			serve(library{port, products.Catalogue() != nil}, response, request)
		}
	}
	return []addon.Operation{
		{Pattern: "GET /v1/media/library", Audience: addon.Members, Handle: handle(library.arrivals)},
		{Pattern: "GET /v1/media/library/artwork/{id}", Audience: addon.Members, Handle: handle(library.artwork)},
	}
}

func libraryAccess(request *http.Request) media.LibraryAccess {
	return media.LibraryAccess{
		Device: request.Header.Get("X-Homelab-Device"),
		Token:  request.Header.Get("X-Homelab-Library"),
	}
}

type arrivalsPage struct {
	Arrivals []arrivalCard `json:"arrivals"`
	Empty    string        `json:"empty"`
}

type arrivalCard struct {
	ID       string `json:"id"`
	Title    string `json:"title"`
	Subtitle string `json:"subtitle,omitempty"`
	// Artwork is a path relative to /v1.
	Artwork string `json:"artwork,omitempty"`
	// Match looks up the arrival in the catalogue.
	Match  string        `json:"match,omitempty"`
	Detail arrivalDetail `json:"detail"`
}

// arrivalDetail is what the title's page adds for this film or episode.
type arrivalDetail struct {
	Caption  string      `json:"caption,omitempty"`
	Overview string      `json:"overview,omitempty"`
	Link     screen.Link `json:"link"`
}

func libraryButton(product, address string) screen.Link {
	return screen.Link{Label: "Open in " + product, Symbol: "play.fill", URL: address}
}

func (l library) arrivals(response http.ResponseWriter, request *http.Request) {
	items, err := l.media.Arrivals(request.Context(), libraryAccess(request))
	if err != nil {
		l.fail(response, err)
		return
	}
	page := arrivalsPage{Arrivals: make([]arrivalCard, 0, len(items)), Empty: "No recent additions."}
	for _, item := range items {
		page.Arrivals = append(page.Arrivals, l.present(item))
	}
	write(response, http.StatusOK, page)
}

func (l library) present(item media.Arrival) arrivalCard {
	card := arrivalCard{
		ID: item.ID, Title: item.Title, Subtitle: "Movie",
		Detail: arrivalDetail{Overview: item.Summary, Link: libraryButton(l.media.Name(), item.Link)},
	}
	if item.Artwork != "" {
		card.Artwork = "media/library/artwork/" + item.Artwork
	}
	if item.Series != "" {
		card.Title, card.Subtitle, card.Detail.Caption = item.Series, "TV show", item.Title
		if item.Season != nil && item.Episode != nil {
			card.Subtitle = media.EpisodeCode(strconv.Itoa(*item.Season), strconv.Itoa(*item.Episode))
			card.Detail.Caption = card.Subtitle + " · " + item.Title
		}
	}
	if l.matches {
		card.Match = matchPath(item.Kind(), card.Title)
	}
	return card
}

func (l library) artwork(response http.ResponseWriter, request *http.Request) {
	image, err := l.media.Artwork(request.Context(), libraryAccess(request), request.PathValue("id"))
	if err != nil {
		l.fail(response, err)
		return
	}
	defer func() {
		if err := image.Body.Close(); err != nil {
			slog.WarnContext(request.Context(), "close library artwork failed")
		}
	}()
	if !strings.HasPrefix(image.ContentType, "image/") {
		l.fail(response, media.ErrUnavailable)
		return
	}
	response.Header().Set("Content-Type", image.ContentType)
	if _, err := io.Copy(response, image.Body); err != nil {
		slog.WarnContext(request.Context(), "send library artwork failed")
	}
}

func (l library) fail(response http.ResponseWriter, err error) {
	status, message := http.StatusBadGateway, "Could not load recent additions from "+l.media.Name()+"."
	if errors.Is(err, media.ErrNoAccess) {
		status, message = http.StatusForbidden, l.media.Name()+" did not give you access to this library."
	}
	if errors.Is(err, media.ErrInvalid) {
		status, message = http.StatusBadRequest, "That picture is not available."
	}
	write(response, status, screen.Failure{Message: message})
}
