// Package deployments holds the rules for workflows that change the homelab and for the
// pull requests that start them.
package deployments

import (
	"context"
	"errors"
	"slices"
	"sync"
	"time"
)

// Status is how a workflow run is doing.
type Status string

const (
	Never            Status = "never"
	Queued           Status = "queued"
	Running          Status = "running"
	AwaitingApproval Status = "awaitingApproval"
	Succeeded        Status = "succeeded"
	Failed           Status = "failed"
	Cancelled        Status = "cancelled"
)

// Active means that a run is about to change by itself.
func (s Status) Active() bool { return s == Queued || s == Running }

// Open runs own their workflow, so another one would race them.
func (s Status) Open() bool { return s.Active() || s == AwaitingApproval }

// Run is one run of a workflow. Started and Finished are zero until they happen.
type Run struct {
	ID                int64
	Status            Status
	URL               string
	Started, Finished time.Time
}

// Duration is zero for a run that hasn't started.
func (r Run) Duration(now time.Time) time.Duration {
	if r.Started.IsZero() {
		return 0
	}
	end := r.Finished
	if r.Status.Open() || end.IsZero() {
		end = now
	}
	return max(0, end.Sub(r.Started))
}

// Readiness says whether a pull request merges cleanly. The forge works it out a little later.
type Readiness string

const (
	Mergeable   Readiness = "mergeable"
	Conflicting Readiness = "conflicting"
	Unknown     Readiness = "unknown"
)

type PullRequest struct {
	Number             int
	Title, Author, URL string
	Draft, Closed      bool
	Readiness          Readiness
	Created            time.Time
}

func (p PullRequest) CanMerge() bool { return p.Readiness == Mergeable && !p.Draft && !p.Closed }

// Description is a pull request with the text that a list leaves out.
type Description struct {
	PullRequest
	Body, Base string
}

// Forge is the port for a product that hosts the code and runs the workflows.
type Forge interface {
	Name() string
	// Workflows are the files that the configuration allows, in their order on screen.
	Workflows() []string
	// WorkflowsURL is a page with every run.
	WorkflowsURL() string
	// Runs are newest first.
	Runs(ctx context.Context, workflow string, limit int) ([]Run, error)
	PullRequests(ctx context.Context) ([]PullRequest, error)
	Describe(ctx context.Context, number int) (Description, error)
	Start(ctx context.Context, workflow string) error
	Cancel(ctx context.Context, run int64) error
	Merge(ctx context.Context, number int) error
}

// Refusal is an answer that a person should read.
type Refusal struct{ Reason string }

func (r Refusal) Error() string { return r.Reason }

var errUnknownWorkflow = errors.New("workflow is not configured")

// Depth is how many runs of each workflow the history reaches back.
const Depth = 20

// Workflow is a workflow file with its runs, newest first.
type Workflow struct {
	File string
	Runs []Run
	// Requested means that it was started and has no new run yet.
	Requested bool
}

// Status is that of the latest run.
func (w Workflow) Status() Status {
	switch {
	case w.Requested:
		return Queued
	case len(w.Runs) == 0:
		return Never
	default:
		return w.Runs[0].Status
	}
}

// Latest is nil when there is no run to show.
func (w Workflow) Latest() *Run {
	if w.Requested || len(w.Runs) == 0 {
		return nil
	}
	return &w.Runs[0]
}

// Board is everything on the Deployments screen.
type Board struct {
	Workflows    []Workflow
	PullRequests []PullRequest
	// Busy means that something is likely to change within seconds.
	Busy bool
}

// settling is how long a change can take to show up as a run.
const settling = 2 * time.Minute

type request struct {
	previous int64
	at       time.Time
}

// Desk reads and changes the forge. It remembers what it asked for until the forge shows it.
type Desk struct {
	mutex    sync.Mutex
	forge    Forge
	requests map[string]request
	changed  time.Time
}

// UseForge is for the addon that adapts one.
func (d *Desk) UseForge(forge Forge) {
	d.mutex.Lock()
	defer d.mutex.Unlock()
	d.forge = forge
}

// Forge is nil when none is enabled.
func (d *Desk) Forge() Forge {
	d.mutex.Lock()
	defer d.mutex.Unlock()
	return d.forge
}

// Read asks for everything at once and fails if any part does.
func (d *Desk) Read(ctx context.Context, now time.Time) (Board, error) {
	forge := d.Forge()
	files := forge.Workflows()
	board := Board{Workflows: make([]Workflow, len(files))}
	failures := make([]error, len(files)+1)
	var group sync.WaitGroup
	for index, file := range files {
		group.Go(func() {
			runs, err := forge.Runs(ctx, file, Depth)
			board.Workflows[index], failures[index] = Workflow{File: file, Runs: runs}, err
		})
	}
	group.Go(func() { board.PullRequests, failures[len(files)] = forge.PullRequests(ctx) })
	group.Wait()
	if err := errors.Join(failures...); err != nil {
		return Board{}, err
	}
	slices.SortFunc(board.PullRequests, func(a, b PullRequest) int { return b.Number - a.Number })
	d.mutex.Lock()
	defer d.mutex.Unlock()
	board.Busy = now.Sub(d.changed) < settling
	for index := range board.Workflows {
		workflow := &board.Workflows[index]
		workflow.Requested = d.waiting(workflow.File, workflow.Runs, now)
		board.Busy = board.Busy || workflow.Status().Active()
	}
	return board, nil
}

// waiting forgets a request once a new run shows up, or when none ever does.
func (d *Desk) waiting(file string, runs []Run, now time.Time) bool {
	asked, found := d.requests[file]
	if !found {
		return false
	}
	if now.Sub(asked.at) > settling || len(runs) > 0 && runs[0].ID != asked.previous {
		delete(d.requests, file)
		return false
	}
	return true
}

// Start runs a workflow, unless a run is still open.
func (d *Desk) Start(ctx context.Context, file string, now time.Time) error {
	forge := d.Forge()
	if !slices.Contains(forge.Workflows(), file) {
		return errUnknownWorkflow
	}
	runs, err := forge.Runs(ctx, file, 1)
	if err != nil {
		return err
	}
	var previous int64
	if len(runs) > 0 {
		previous = runs[0].ID
	}
	d.mutex.Lock()
	if d.waiting(file, runs, now) || len(runs) > 0 && runs[0].Status.Open() {
		d.mutex.Unlock()
		return Refusal{"This workflow is already running."}
	}
	if d.requests == nil {
		d.requests = map[string]request{}
	}
	// Recorded before asking, so that a second tap can't start it twice.
	d.requests[file] = request{previous, now}
	d.changed = now
	d.mutex.Unlock()
	if err := forge.Start(ctx, file); err != nil {
		d.mutex.Lock()
		defer d.mutex.Unlock()
		delete(d.requests, file)
		return err
	}
	return nil
}

func (d *Desk) Cancel(ctx context.Context, run int64, now time.Time) error {
	if err := d.Forge().Cancel(ctx, run); err != nil {
		return err
	}
	d.touch(now)
	return nil
}

// Merge checks again, because the pull request can have changed since the screen loaded.
func (d *Desk) Merge(ctx context.Context, number int, now time.Time) error {
	forge := d.Forge()
	current, err := forge.Describe(ctx, number)
	if err != nil {
		return err
	}
	if !current.CanMerge() {
		return Refusal{"This pull request can't be merged now."}
	}
	if err := forge.Merge(ctx, number); err != nil {
		return err
	}
	d.touch(now)
	return nil
}

func (d *Desk) touch(now time.Time) {
	d.mutex.Lock()
	defer d.mutex.Unlock()
	d.changed = now
}
