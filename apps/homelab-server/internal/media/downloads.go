// Package media holds the rules for films and series, whichever products provide them.
// Products are adapters that implement the interfaces declared here.
package media

import (
	"context"
	"errors"
	"sort"
	"time"
)

var (
	ErrInvalid          = errors.New("invalid media command")
	ErrSpeedModeChanged = errors.New("speed mode changed")
)

// State is what a download is doing, in the words shown to people.
type State string

const (
	Downloading     State = "Downloading"
	Downloaded      State = "Downloaded"
	Paused          State = "Paused"
	Queued          State = "Queued"
	Stalled         State = "Stalled"
	Checking        State = "Checking"
	GettingMetadata State = "Getting metadata"
	Moving          State = "Moving"
	MissingFiles    State = "Missing files"
	Failed          State = "Error"
)

type Download struct {
	ID       string
	Name     string
	State    State
	Stopped  bool
	Progress float64
	Size     int64
	// Speed is in bytes a second. It is nil when nothing is being transferred.
	Speed *int64
	// Remaining is zero when it is unknown.
	Remaining time.Duration
	// Position is the place in the queue from 1, or zero outside it.
	Position int
}

// RetryLabel names the retry that suits the download's state. It is empty when there is none.
func (d Download) RetryLabel() string {
	if d.State == Failed || d.State == MissingFiles {
		return "Recheck files"
	}
	if d.State == Stalled {
		return "Retry tracker"
	}
	return ""
}

type DownloadAction string

const (
	Pause           DownloadAction = "pause"
	Resume          DownloadAction = "resume"
	Retry           DownloadAction = "retry"
	Remove          DownloadAction = "remove"
	RemoveWithFiles DownloadAction = "remove-with-files"
)

type Direction string

const (
	Incoming Direction = "download"
	Outgoing Direction = "upload"
)

// Speeds holds limits in bytes a second. Zero or less is unlimited.
type Speeds struct {
	// Alternative is the slower second set of limits. Reads and writes apply to the active set.
	Alternative bool
	Download    int
	Upload      int
	Maximum     int
}

// DownloadClient is the port for a product that downloads files.
type DownloadClient interface {
	// Name is the product's name, for wording shown to people.
	Name() string
	List(ctx context.Context) ([]Download, error)
	Apply(ctx context.Context, action DownloadAction, id string) error
	// ApplyToAll accepts only Pause and Resume.
	ApplyToAll(ctx context.Context, action DownloadAction) error
	Speeds(ctx context.Context) (Speeds, error)
	UseAlternativeSpeeds(ctx context.Context, enabled bool) error
	SetSpeed(ctx context.Context, direction Direction, bytes int) error
}

// Downloads applies the same rules to every download client.
type Downloads struct {
	client DownloadClient
}

func NewDownloads(client DownloadClient) *Downloads {
	return &Downloads{client: client}
}

func (d *Downloads) Name() string { return d.client.Name() }

// List returns unfinished downloads first, then follows the queue order.
func (d *Downloads) List(ctx context.Context) ([]Download, error) {
	items, err := d.client.List(ctx)
	if err != nil {
		return nil, err
	}
	sort.SliceStable(items, func(first, second int) bool {
		left, right := items[first], items[second]
		if (left.Progress >= 1) != (right.Progress >= 1) {
			return left.Progress < 1
		}
		if left.Position != right.Position {
			return left.Position < right.Position
		}
		return left.Name < right.Name
	})
	return items, nil
}

func (d *Downloads) Apply(ctx context.Context, action DownloadAction, id string) error {
	switch action {
	case Pause, Resume, Retry, Remove, RemoveWithFiles:
		return d.client.Apply(ctx, action, id)
	default:
		return ErrInvalid
	}
}

// ApplyToAll never removes anything, so one mistake can't empty the queue.
func (d *Downloads) ApplyToAll(ctx context.Context, action DownloadAction) error {
	if action != Pause && action != Resume {
		return ErrInvalid
	}
	return d.client.ApplyToAll(ctx, action)
}

func (d *Downloads) Speeds(ctx context.Context) (Speeds, error) {
	return d.client.Speeds(ctx)
}

func (d *Downloads) UseAlternativeSpeeds(ctx context.Context, enabled bool) error {
	return d.client.UseAlternativeSpeeds(ctx, enabled)
}

// SetSpeed fails if the active set is no longer the one the person was editing.
func (d *Downloads) SetSpeed(ctx context.Context, alternative bool, direction Direction, bytes int) error {
	if direction != Incoming && direction != Outgoing || bytes < 0 {
		return ErrInvalid
	}
	speeds, err := d.client.Speeds(ctx)
	if err != nil {
		return err
	}
	if bytes > speeds.Maximum {
		return ErrInvalid
	}
	if speeds.Alternative != alternative {
		return ErrSpeedModeChanged
	}
	return d.client.SetSpeed(ctx, direction, bytes)
}
