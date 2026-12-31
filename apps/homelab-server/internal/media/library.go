package media

import (
	"context"
	"errors"
	"io"
	"time"
)

var (
	ErrUnavailable = errors.New("media service unavailable")
	ErrNoAccess    = errors.New("no access to this library")
	ErrExpired     = errors.New("sign-in expired")
)

type Kind string

const (
	Movie  Kind = "movie"
	Series Kind = "tv"
)

// TitleID identifies a film or series by its TMDB number.
type TitleID struct {
	Kind Kind
	ID   int
}

// LibraryAccess is one person's own grant to a library. The phone keeps it and sends it each time.
type LibraryAccess struct {
	Device string
	Token  string
}

// Arrival is something recently added to the library.
type Arrival struct {
	ID    string
	Title string
	// Series, Season and Episode are empty for a film.
	Series  string
	Season  *int
	Episode *int
	Summary string
	// Artwork is passed back to the library to fetch the picture. It is empty when there is none.
	Artwork string
	// Link opens the item in the library's own app.
	Link string
}

func (a Arrival) Kind() Kind {
	if a.Series == "" {
		return Movie
	}
	return Series
}

// Image must be closed by the caller.
type Image struct {
	ContentType string
	Body        io.ReadCloser
}

// Library is the port for a product that holds and plays media.
type Library interface {
	// Name is the product's name, for wording shown to people.
	Name() string
	Arrivals(ctx context.Context, access LibraryAccess) ([]Arrival, error)
	Artwork(ctx context.Context, access LibraryAccess, artwork string) (Image, error)
	// Watched returns the latest first. It is empty when history can't be read.
	Watched(ctx context.Context, access LibraryAccess) []TitleID
}

// Grant is a sign-in that the person approves in their browser.
type Grant struct {
	ID      int
	URL     string
	Expires time.Time
}

// SignIn is the port for the product whose accounts open the library and requests.
type SignIn interface {
	Name() string
	Begin(ctx context.Context, device string) (Grant, error)
	// Token is empty until the person approves the grant.
	Token(ctx context.Context, device string, grant int) (string, error)
}
