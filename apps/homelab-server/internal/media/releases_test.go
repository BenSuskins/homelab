package media

import (
	"context"
	"errors"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

type slowSearcher struct {
	Searcher
	searches, grabs atomic.Int32
	refusal         error
}

func (s *slowSearcher) Releases(ctx context.Context, _ Target) ([]Release, error) {
	s.searches.Add(1)
	time.Sleep(time.Minute)
	return []Release{{ID: "good", Downloadable: true}, {ID: "unknown"}}, ctx.Err()
}

func (s *slowSearcher) Grab(context.Context, Release) error {
	s.grabs.Add(1)
	time.Sleep(time.Second)
	return s.refusal
}

func TestReleaseSearchOutlivesItsRequest(test *testing.T) {
	synctest.Test(test, func(test *testing.T) {
		searcher, searches := new(slowSearcher), new(ReleaseSearches)
		ctx, cancel := context.WithCancel(test.Context())
		one, other := 1, 1
		number := searches.Start(ctx, searcher, Target{Kind: Series, Record: 5, Season: &one})
		if shared := searches.Start(ctx, searcher, Target{Kind: Series, Record: 5, Season: &other}); shared != number {
			test.Error("started the same search twice")
		}
		cancel()
		if search, err := searches.Get(Series, number); err != nil || !search.Running {
			test.Errorf("%+v %v", search, err)
		}
		time.Sleep(2 * time.Minute)
		search, err := searches.Get(Series, number)
		if err != nil || search.Running || search.Err != nil || len(search.Releases) != 2 || searcher.searches.Load() != 1 {
			test.Errorf("%+v %v", search, err)
		}
		if _, err := searches.Get(Movie, number); !errors.Is(err, ErrChanged) {
			test.Error("found a series among the films")
		}
		time.Sleep(releaseLifetime)
		if _, err := searches.Get(Series, number); !errors.Is(err, ErrChanged) {
			test.Error("kept stale results")
		}
	})
}

func grabTwice(test *testing.T, searches *ReleaseSearches, searcher Searcher, number int) Job {
	test.Helper()
	for range 2 {
		if err := searches.Grab(test.Context(), searcher, Movie, number, 0); err != nil {
			test.Fatal(err)
		}
	}
	if job, err := searches.Grabbed(Movie, number, 0); err != nil || !job.Running {
		test.Errorf("%+v %v", job, err)
	}
	time.Sleep(time.Minute)
	job, err := searches.Grabbed(Movie, number, 0)
	if err != nil {
		test.Fatal(err)
	}
	return job
}

func TestGrabOnlyRepeatsAfterAFailure(test *testing.T) {
	synctest.Test(test, func(test *testing.T) {
		searcher, searches := &slowSearcher{refusal: ErrUnavailable}, new(ReleaseSearches)
		number := searches.Start(test.Context(), searcher, Target{Kind: Movie, Record: 5})
		time.Sleep(2 * time.Minute)
		if job := grabTwice(test, searches, searcher, number); !errors.Is(job.Err, ErrUnavailable) {
			test.Errorf("%+v", job)
		}
		searcher.refusal = nil
		if job := grabTwice(test, searches, searcher, number); job.Err != nil {
			test.Errorf("%+v", job)
		}
		if err := searches.Grab(test.Context(), searcher, Movie, number, 0); err != nil || searcher.grabs.Load() != 2 {
			test.Error("downloaded a release again", err, searcher.grabs.Load())
		}
		for _, index := range []int{-1, 1, 2} {
			if err := searches.Grab(test.Context(), searcher, Movie, number, index); !errors.Is(err, ErrInvalid) {
				test.Errorf("release %d: %v", index, err)
			}
		}
	})
}
