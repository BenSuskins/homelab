package media

import (
	"context"
	"slices"
	"sync"
	"time"
)

// Release is one copy that somebody offers.
type Release struct {
	// ID and Indexer identify the release to the searcher.
	ID      string
	Indexer int
	Name    string
	Source  string
	Quality string
	Bytes   int64
	Days    int
	// Seeders is nil when the source has none.
	Seeders *int
	// Rejections say why the searcher wouldn't choose it.
	Rejections []string
	// Downloadable is false when the searcher can't tell what the release holds.
	Downloadable bool
}

// Delivery is a release on its way into the library.
type Delivery struct {
	ID      int
	Release string
	// Progress runs from 0 to 1. It is nil when it isn't known.
	Progress *float64
	Problems []string
	// Stuck means that it finished downloading but couldn't be put in the library.
	Stuck bool
	// Matched is false when the searcher doesn't know which title it is, so it can't be replaced.
	Matched bool
}

const (
	releaseSearchLimit = 3 * time.Minute
	grabLimit          = time.Minute
	// The searcher forgets its results after half an hour, so they can't be used later than that.
	releaseLifetime = 30 * time.Minute
)

// Job is some work that outlives the call that started it.
type Job struct {
	Running bool
	Err     error
}

// ReleaseSearch is an interactive search: the person picks a release from the results.
type ReleaseSearch struct {
	Job
	Target   Target
	Releases []Release
}

// ReleaseSearches runs interactive searches in the background, because one can take over a
// minute, and keeps the results for as long as the searcher honours them.
type ReleaseSearches struct {
	mutex    sync.Mutex
	last     int
	searches map[int]*keptSearch
}

type keptSearch struct {
	ReleaseSearch
	started time.Time
	grabs   map[int]Job
}

// Start returns the number of the search. A search that is still running for the same target is shared.
func (r *ReleaseSearches) Start(ctx context.Context, searcher Searcher, target Target) int {
	r.mutex.Lock()
	defer r.mutex.Unlock()
	for number, search := range r.searches {
		if search.Running && search.Target.equal(target) {
			return number
		}
		if !search.Running && time.Since(search.started) > releaseLifetime {
			delete(r.searches, number)
		}
	}
	if r.searches == nil {
		r.searches = map[int]*keptSearch{}
	}
	r.last++
	search := &keptSearch{
		ReleaseSearch: ReleaseSearch{Job: Job{Running: true}, Target: target},
		started:       time.Now(), grabs: map[int]Job{},
	}
	r.searches[r.last] = search
	go func() {
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), releaseSearchLimit)
		defer cancel()
		releases, err := searcher.Releases(ctx, target)
		r.mutex.Lock()
		defer r.mutex.Unlock()
		search.Releases, search.Job = releases, Job{Err: err}
	}()
	return r.last
}

func (t Target) equal(other Target) bool {
	sameSeason := t.Season == other.Season || t.Season != nil && other.Season != nil && *t.Season == *other.Season
	return sameSeason && t.Kind == other.Kind && t.Record == other.Record && t.Episode == other.Episode
}

// Get returns ErrChanged when the results are gone.
func (r *ReleaseSearches) Get(kind Kind, number int) (ReleaseSearch, error) {
	r.mutex.Lock()
	defer r.mutex.Unlock()
	search, err := r.find(kind, number)
	if err != nil {
		return ReleaseSearch{}, err
	}
	result := search.ReleaseSearch
	result.Releases = slices.Clone(result.Releases)
	return result, nil
}

func (r *ReleaseSearches) find(kind Kind, number int) (*keptSearch, error) {
	search := r.searches[number]
	if search == nil || search.Target.Kind != kind || time.Since(search.started) > releaseLifetime {
		return nil, ErrChanged
	}
	return search, nil
}

// Grab sends a release for download in the background, because the source can be slow to hand it over.
// Asking again while that runs, or after it worked, does nothing.
func (r *ReleaseSearches) Grab(ctx context.Context, searcher Searcher, kind Kind, number, index int) error {
	r.mutex.Lock()
	defer r.mutex.Unlock()
	search, err := r.find(kind, number)
	if err != nil {
		return err
	}
	if index < 0 || index >= len(search.Releases) || !search.Releases[index].Downloadable {
		return ErrInvalid
	}
	if job, asked := search.grabs[index]; asked && job.Err == nil {
		return nil
	}
	search.grabs[index] = Job{Running: true}
	release := search.Releases[index]
	go func() {
		ctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), grabLimit)
		defer cancel()
		err := searcher.Grab(ctx, release)
		r.mutex.Lock()
		defer r.mutex.Unlock()
		search.grabs[index] = Job{Err: err}
	}()
	return nil
}

// Grabbed reports on Grab. It returns ErrChanged for a release that nobody asked for.
func (r *ReleaseSearches) Grabbed(kind Kind, number, index int) (Job, error) {
	r.mutex.Lock()
	defer r.mutex.Unlock()
	search, err := r.find(kind, number)
	if err != nil {
		return Job{}, err
	}
	job, asked := search.grabs[index]
	if !asked {
		return Job{}, ErrChanged
	}
	return job, nil
}
