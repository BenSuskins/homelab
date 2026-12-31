package deployments

import (
	"context"
	"errors"
	"testing"
	"time"
)

type fakeForge struct {
	Forge
	runs    map[string][]Run
	pull    Description
	started int
	merged  int
	failure error
}

func (*fakeForge) Workflows() []string { return []string{"update.yml", "clean.yml"} }

func (f *fakeForge) Runs(_ context.Context, workflow string, _ int) ([]Run, error) {
	return f.runs[workflow], f.failure
}

func (*fakeForge) PullRequests(context.Context) ([]PullRequest, error) {
	return []PullRequest{{Number: 1}, {Number: 3}, {Number: 2}}, nil
}

func (f *fakeForge) Describe(context.Context, int) (Description, error) { return f.pull, nil }

func (f *fakeForge) Start(context.Context, string) error {
	f.started++
	return f.failure
}

func (f *fakeForge) Merge(context.Context, int) error {
	f.merged++
	return nil
}

var now = time.Unix(10_000, 0)

func read(test *testing.T, desk *Desk, at time.Time) Board {
	test.Helper()
	board, err := desk.Read(test.Context(), at)
	if err != nil {
		test.Fatal(err)
	}
	return board
}

func TestStartedWorkflowIsQueuedUntilItsRunShows(test *testing.T) {
	forge := &fakeForge{runs: map[string][]Run{"update.yml": {{ID: 1, Status: Succeeded}}}}
	desk := new(Desk)
	desk.UseForge(forge)
	board := read(test, desk, now)
	if board.Busy || board.Workflows[0].Status() != Succeeded || board.Workflows[1].Status() != Never ||
		board.PullRequests[0].Number != 3 {
		test.Errorf("%+v", board)
	}
	if err := desk.Start(test.Context(), "update.yml", now); err != nil {
		test.Fatal(err)
	}
	if board = read(test, desk, now); !board.Busy || board.Workflows[0].Status() != Queued || board.Workflows[0].Latest() != nil {
		test.Errorf("%+v", board)
	}
	var refusal Refusal
	if err := desk.Start(test.Context(), "update.yml", now); !errors.As(err, &refusal) || forge.started != 1 {
		test.Errorf("started %d times, %v", forge.started, err)
	}
	forge.runs["update.yml"] = []Run{{ID: 2, Status: Running}, {ID: 1, Status: Succeeded}}
	if board = read(test, desk, now); board.Workflows[0].Status() != Running {
		test.Errorf("%+v", board)
	}
	if err := desk.Start(test.Context(), "update.yml", now); !errors.As(err, &refusal) {
		test.Error("started beside an open run")
	}
	if err := desk.Start(test.Context(), "other.yml", now); err == nil {
		test.Error("started a workflow that isn't configured")
	}
}

func TestRequestThatNeverRunsIsForgotten(test *testing.T) {
	desk := new(Desk)
	forge := &fakeForge{}
	desk.UseForge(forge)
	if err := desk.Start(test.Context(), "clean.yml", now); err != nil {
		test.Fatal(err)
	}
	if board := read(test, desk, now.Add(settling+1)); board.Busy || board.Workflows[1].Status() != Never {
		test.Errorf("%+v", board)
	}
	forge.failure = errors.New("offline")
	if _, err := desk.Read(test.Context(), now); err == nil {
		test.Error("no failure")
	}
}

func TestMergeChecksThePullRequestAgain(test *testing.T) {
	forge := &fakeForge{pull: Description{PullRequest: PullRequest{Readiness: Mergeable, Draft: true}}}
	desk := new(Desk)
	desk.UseForge(forge)
	if err := desk.Merge(test.Context(), 1, now); err == nil || forge.merged != 0 {
		test.Error("merged a draft")
	}
	forge.pull.Draft = false
	if err := desk.Merge(test.Context(), 1, now); err != nil || forge.merged != 1 {
		test.Error(err)
	}
	if !read(test, desk, now).Busy {
		test.Error("a merge starts a deployment")
	}
}

func TestDuration(test *testing.T) {
	start := now.Add(-time.Minute)
	for _, run := range []struct {
		Run
		want time.Duration
	}{
		{Run{Status: Queued}, 0},
		{Run{Status: Running, Started: start}, time.Minute},
		{Run{Status: Failed, Started: start, Finished: start.Add(time.Second)}, time.Second},
	} {
		if got := run.Duration(now); got != run.want {
			test.Errorf("%s took %s", run.Status, got)
		}
	}
}
