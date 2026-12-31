package httpapi

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

type signIn struct{ media media.SignIn }

func signInRoutes(products *media.Products) []addon.Operation {
	handle := func(serve func(signIn, http.ResponseWriter, *http.Request)) http.HandlerFunc {
		return func(response http.ResponseWriter, request *http.Request) {
			port := products.SignIn()
			if port == nil {
				missing(response, "a media sign-in")
				return
			}
			serve(signIn{port}, response, request)
		}
	}
	return []addon.Operation{
		{Pattern: "GET /v1/media/sign-in", Audience: addon.Members, Handle: handle(signIn.prompt)},
		{Pattern: "POST /v1/media/sign-in", Audience: addon.Members, Handle: handle(signIn.begin)},
		{Pattern: "GET /v1/media/sign-in/{id}", Audience: addon.Members, Handle: handle(signIn.poll)},
	}
}

type signInPrompt struct {
	Title   string `json:"title"`
	Symbol  string `json:"symbol"`
	Message string `json:"message"`
	Button  string `json:"button"`
}

func (s signIn) prompt(response http.ResponseWriter, _ *http.Request) {
	write(response, http.StatusOK, signInPrompt{
		Title: "Media", Symbol: "play.rectangle.on.rectangle",
		Message: "Sign in with " + s.media.Name() + " to search your library and request movies or TV.",
		Button:  "Continue with " + s.media.Name(),
	})
}

type signInGrant struct {
	ID int `json:"id"`
	// Expires is in seconds since 1970.
	Expires int64       `json:"expires"`
	Waiting string      `json:"waiting"`
	Expired string      `json:"expired"`
	Link    screen.Link `json:"link"`
}

func (s signIn) begin(response http.ResponseWriter, request *http.Request) {
	grant, err := s.media.Begin(request.Context(), request.Header.Get("X-Homelab-Device"))
	if err != nil {
		s.fail(response, err)
		return
	}
	write(response, http.StatusOK, signInGrant{
		ID: grant.ID, Expires: grant.Expires.Unix(),
		Waiting: "Waiting for " + s.media.Name() + " authorization",
		Expired: s.expired(),
		Link:    screen.Link{Label: "Open " + s.media.Name(), Symbol: "arrow.up.right", URL: grant.URL},
	})
}

func (s signIn) poll(response http.ResponseWriter, request *http.Request) {
	grant, err := strconv.Atoi(request.PathValue("id"))
	if err != nil || grant <= 0 {
		s.fail(response, media.ErrInvalid)
		return
	}
	token, err := s.media.Token(request.Context(), request.Header.Get("X-Homelab-Device"), grant)
	if err != nil {
		s.fail(response, err)
		return
	}
	write(response, http.StatusOK, struct {
		Token string `json:"token,omitempty"`
	}{token})
}

func (s signIn) expired() string {
	return "The " + s.media.Name() + " sign-in code expired. Start again."
}

func (s signIn) fail(response http.ResponseWriter, err error) {
	status, message := http.StatusBadGateway, "Cannot reach "+s.media.Name()+"."
	if errors.Is(err, media.ErrExpired) {
		status, message = http.StatusGone, s.expired()
	}
	if errors.Is(err, media.ErrInvalid) {
		status, message = http.StatusBadRequest, "That sign-in is not valid. Start again."
	}
	write(response, status, screen.Failure{Message: message})
}
