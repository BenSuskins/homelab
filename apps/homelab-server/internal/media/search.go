package media

import (
	"context"
	"time"
)

// Target is what to find a copy of: a film, a series, or part of one.
type Target struct {
	Kind Kind
	// Record is the searcher's own number for the film or series.
	Record int
	// Season is nil for the whole series. Season 0 holds the specials.
	Season *int
	// Episode is the searcher's own number for one episode, or 0.
	Episode int
}

// Holding is what the searcher knows about a title.
type Holding struct {
	Record int
	// Monitored means that the searcher looks after the title.
	Monitored bool
	// Downloaded only applies to a film.
	Downloaded bool
	// Seasons is empty for a film.
	Seasons []HeldSeason
}

// HeldSeason counts the monitored episodes that have aired, and those with a file.
type HeldSeason struct {
	Number     int
	Monitored  bool
	Aired      int
	Downloaded int
}

type Episode struct {
	ID         int
	Number     int
	Name       string
	Monitored  bool
	Downloaded bool
	// Airs is zero when no date is known.
	Airs time.Time
}

func (e Episode) Aired(now time.Time) bool { return !e.Airs.IsZero() && e.Airs.Before(now) }

// SeasonHolding is one season with its episodes.
type SeasonHolding struct {
	// Monitored means that a search for the whole season can find something.
	Monitored bool
	Episodes  []Episode
}

// SearchProgress is how far a search has got.
type SearchProgress struct {
	Running bool
	Failed  bool
	// Found counts the releases sent for download. It is nil when it isn't known.
	Found *int
}

// Searcher is the port for a product that finds copies of films or series and files them.
type Searcher interface {
	Name() string
	// Find returns nil when the title hasn't been added.
	Find(ctx context.Context, title Title) (*Holding, error)
	Season(ctx context.Context, record, season int) (SeasonHolding, error)
	// Search starts looking, and downloads what suits best. It returns a number for Progress.
	Search(ctx context.Context, target Target) (int, error)
	Progress(ctx context.Context, search int) (SearchProgress, error)

	// Releases lists what is on offer for a film, a season or an episode, best first.
	// It can take over a minute.
	Releases(ctx context.Context, target Target) ([]Release, error)
	// Grab downloads one of the Releases. It returns ErrChanged when the searcher has forgotten it.
	Grab(ctx context.Context, release Release) error
	// Deliveries are the downloads for one film or series, or for all of them when record is 0.
	Deliveries(ctx context.Context, record int) ([]Delivery, error)
	// Replace deletes a delivery, blocks its release and searches again, like Search.
	// It returns ErrInvalid for a delivery that isn't Matched.
	Replace(ctx context.Context, delivery int) (int, error)
}
