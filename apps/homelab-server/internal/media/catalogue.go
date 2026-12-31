package media

import (
	"context"
	"errors"
	"time"
)

var (
	// ErrSignedOut means that the person has to sign in to the catalogue again.
	ErrSignedOut = errors.New("signed out of the catalogue")
	// ErrChanged means that something else changed the title or request first.
	ErrChanged = errors.New("changed since it was read")
)

// Refusal carries a product's own explanation to the person.
type Refusal struct {
	Reason  error
	Message string
}

func (r Refusal) Error() string { return r.Reason.Error() }
func (r Refusal) Unwrap() error { return r.Reason }

// Session is one person's sign-in to the catalogue. The phone keeps the token.
// The catalogue may replace it during any call.
type Session struct{ Token string }

// Badge is a state in words, with the symbol and tone that go with it.
type Badge struct{ Symbol, Label, Tone string }

// Title is a film or series as it appears in a list.
type Title struct {
	TitleID
	// TVDB is a series' number in TheTVDB, for products that go by that. 0 means unknown.
	TVDB     int
	Name     string
	Overview string
	Poster   string
	Badge    *Badge
}

// TitlePage is one page of titles out of Pages. Pages is 0 when it isn't known.
type TitlePage struct {
	Titles []Title
	Pages  int
}

// Feed is a way of finding titles nobody searched for.
type Feed string

const (
	Popular  Feed = "popular"
	Trending Feed = "trending"
	Upcoming Feed = "upcoming"
)

type Genre struct {
	ID    int
	Name  string
	Image string
}

// Shelf is a row of suggestions with the reason for them as its name.
type Shelf struct {
	Name   string
	Titles []Title
}

type Season struct {
	Number   int
	Name     string
	Episodes *int
}

type Quality struct {
	ID   int
	Name string
}

type CastMember struct{ Name, Character, Photo string }

// Transfer is how far the files for a request have got.
type Transfer struct {
	Stage string
	// Fraction is nil when progress isn't known.
	Fraction *float64
	// Remaining is zero when it is unknown.
	Remaining time.Duration
}

// Request is somebody's wish for a title, and how far it has got.
type Request struct {
	ID       int
	Title    TitleID
	Name     string
	UltraHD  bool
	Status   RequestStatus
	Cover    *Badge
	Transfer *Transfer
	Seasons  []int
	Quality  *int
	// Added is when a film reached the library. It is zero for a series, and when it isn't known.
	Added time.Time
}

// TitleDetails is everything a person can see and do about one title.
type TitleDetails struct {
	Title
	Backdrop string
	Trailer  string
	Summary  string
	Genres   []string
	Cast     []CastMember
	// Link opens the title in the library's own app. It is empty until the library has it.
	Link string

	Request *Request
	Notice  string
	// QualityName describes the quality of Request.
	QualityName string
	// SeasonsHeading and Requested describe the seasons already asked for.
	SeasonsHeading string
	Requested      []Season

	// RequestLabel is empty when there is nothing left to request.
	RequestLabel string
	// More means that some seasons are requested already, so the rest are chosen one by one.
	More            bool
	Remaining       []Season
	RequestQuality  *int
	Qualities       []Quality
	DefaultQuality  string
	EditableSeasons []int

	CanEdit          bool
	CanDeleteRequest bool
	// Record identifies the title for deletion. It is nil when this person can't delete it.
	Record *int
}

// Order is what a person chose when they made or edited a request.
type Order struct {
	Quality *int
	// Seasons is nil for all of them, and for a film.
	Seasons []int
}

type RequestQuery struct {
	Everyone bool
	// Kind is empty for both.
	Kind   Kind
	Status RequestStatus
	Offset uint64
}

type RequestStatus string

const (
	AnyStatus  RequestStatus = "all"
	Pending    RequestStatus = "pending"
	Processing RequestStatus = "processing"
	Ready      RequestStatus = "ready"
	Issues     RequestStatus = "issues"
)

type RequestPage struct {
	Requests []Request
	// Breakdown counts the requests on this page by status, unfinished work first.
	Breakdown string
	// Total covers every page. It is nil when it isn't known.
	Total *uint64
	Next  uint64
	More  bool
	// SeesEveryone means that this person may ask for everyone's requests.
	SeesEveryone bool
}

// Catalogue is the port for a product that finds titles and takes requests for them.
type Catalogue interface {
	Name() string
	// SignIn swaps a token from the SignIn port for a session.
	SignIn(ctx context.Context, session *Session, token string) error
	SignOut(ctx context.Context, session *Session) error

	Search(ctx context.Context, session *Session, query string) ([]Title, error)
	Discover(ctx context.Context, session *Session, feed Feed, kind Kind, page int) (TitlePage, error)
	Genres(ctx context.Context, session *Session, kind Kind) ([]Genre, error)
	Genre(ctx context.Context, session *Session, kind Kind, genre, page int) (TitlePage, error)
	// Suggest builds shelves from what the person watched and requested.
	Suggest(ctx context.Context, session *Session, watched []TitleID) ([]Shelf, error)

	Title(ctx context.Context, session *Session, title TitleID) (Title, error)
	// Details picks the most relevant request when request is 0.
	Details(ctx context.Context, session *Session, title TitleID, request int) (TitleDetails, error)
	// Delete removes the title, its files and its requests.
	Delete(ctx context.Context, session *Session, title TitleID, record int) error

	Requests(ctx context.Context, session *Session, query RequestQuery) (RequestPage, error)
	MakeRequest(ctx context.Context, session *Session, title TitleID, order Order) error
	EditRequest(ctx context.Context, session *Session, request int, order Order) (Request, error)
	DeleteRequest(ctx context.Context, session *Session, request int) error
	// Imports says how each download is getting on in the library, by download ID.
	Imports(ctx context.Context, session *Session) (map[string]string, error)
}

// Match finds the title that a library item belongs to, or nil.
func Match(ctx context.Context, catalogue Catalogue, session *Session, name string, kind Kind) (*Title, error) {
	titles, err := catalogue.Search(ctx, session, name)
	if err != nil {
		return nil, err
	}
	for _, title := range titles {
		if title.Kind == kind && normalized(title.Name) == normalized(name) {
			return &title, nil
		}
	}
	return nil, nil
}
