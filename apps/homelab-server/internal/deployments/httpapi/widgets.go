package httpapi

import (
	"fmt"
	"net/http"
	"slices"
	"strconv"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/deployments"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

const (
	widgetRows    = 3
	widgetRefresh = 15 * time.Minute
	// widgetActive is the refresh while a workflow runs.
	widgetActive = 5 * time.Minute
	// widgetLife outlasts the refresh, because iOS is often late.
	widgetLife = 30 * time.Minute
	lastKnown  = "Last known"
	// unsure is the symbol for readings that are too old.
	unsure = "questionmark.circle"
)

func (a api) widget(
	draw func(board deployments.Board, expired bool) screen.Face,
) func(*http.Request, time.Time) (any, error) {
	return func(request *http.Request, now time.Time) (any, error) {
		board, err := a.desk.Read(request.Context(), now)
		if err != nil {
			return nil, err
		}
		refresh := widgetRefresh
		if board.Busy {
			refresh = widgetActive
		}
		return screen.Widget{
			Updated: now.Unix(), Expires: now.Add(widgetLife).Unix(), Refresh: int(refresh.Seconds()),
			Now: draw(board, false), Expired: draw(board, true),
		}, nil
	}
}

// workflowFace leads with the workflow that most needs a look.
func workflowFace(board deployments.Board, expired bool) screen.Face {
	worst := slices.MaxFunc(board.Workflows, func(a, b deployments.Workflow) int {
		return urgency(a.Status()) - urgency(b.Status())
	})
	name, _ := describe(worst.File)
	word, _ := words(worst.Status())
	detail, moment := outcome(worst)
	mood := moodFor(worst.Status())
	title, inline := name, name+" · "+word
	if expired {
		mood = mood.old()
		title, inline = lastKnown+" · "+name, "Homelab · out of date"
	}
	face := screen.Face{
		Tone:  mood.tone,
		Small: screen.SmallFace{Heading: "Homelab", Title: title, Detail: detail, Time: moment},
		Wide:  screen.WideFace{Heading: mood.heading, Footnote: openPulls(len(board.PullRequests))},
		Lock: screen.LockFace{
			Symbol: mood.symbol, Short: mood.short, Heading: "Homelab", Title: title, Detail: detail, Time: moment, Inline: inline,
		},
	}
	for _, workflow := range board.Workflows {
		row := screen.WidgetRow{}
		row.Title, _ = describe(workflow.File)
		row.Detail, row.Time = outcome(workflow)
		_, row.Tone = words(workflow.Status())
		if expired {
			row.Tone = secondary
		}
		face.Small.Bars = append(face.Small.Bars, row.Tone)
		face.Wide.Rows = append(face.Wide.Rows, row)
	}
	return face
}

// mood is how one status looks when it speaks for every workflow.
type mood struct{ heading, short, symbol, tone string }

func (mood) old() mood { return mood{"Last known status", "OLD", unsure, secondary} }

func moodFor(status deployments.Status) mood {
	switch status {
	case deployments.Failed:
		return mood{"Needs attention", "FAIL", "exclamationmark.triangle.fill", negative}
	case deployments.Queued, deployments.Running:
		return mood{"Running", "RUN", "arrow.trianglehead.2.clockwise.rotate.90", progress}
	case deployments.AwaitingApproval:
		return mood{"Awaiting approval", "WAIT", "clock", warning}
	case deployments.Never, deployments.Succeeded, deployments.Cancelled:
	}
	return mood{"All green", "OK", "server.rack", positive}
}

func urgency(status deployments.Status) int {
	const failed, active, waiting = 3, 2, 1
	switch status {
	case deployments.Failed:
		return failed
	case deployments.Queued, deployments.Running:
		return active
	case deployments.AwaitingApproval:
		return waiting
	case deployments.Never, deployments.Succeeded, deployments.Cancelled:
	}
	return 0
}

// outcome says how the latest run went and when, in Unix seconds. The app words the time
// itself, because a widget can show the same answer for hours.
func outcome(workflow deployments.Workflow) (detail string, at int64) {
	word, _ := words(workflow.Status())
	run := workflow.Latest()
	switch {
	case run == nil || run.Started.IsZero():
		return word, 0
	case run.Status.Open() || run.Finished.IsZero():
		return word, run.Started.Unix()
	default:
		return word + " · " + duration(run.Duration(run.Finished)), run.Finished.Unix()
	}
}

// pullFace puts the pull requests that can merge first, because the others can wait.
func pullFace(board deployments.Board, expired bool) screen.Face {
	const heading = "Pull requests"
	pulls := slices.Clone(board.PullRequests)
	slices.SortStableFunc(pulls, func(a, b deployments.PullRequest) int {
		switch {
		case a.CanMerge() == b.CanMerge():
			return 0
		case a.CanMerge():
			return -1
		default:
			return 1
		}
	})
	mergeable := ready(pulls)
	summary, line := strconv.Itoa(mergeable)+" ready", fmt.Sprintf("%d open · %d ready", len(pulls), mergeable)
	tone := secondary
	if len(pulls) == 0 {
		summary, line = "none open", openPulls(0)
	}
	if mergeable > 0 && !expired {
		tone = "accent"
	}
	face := screen.Face{
		Tone:  tone,
		Small: screen.SmallFace{Heading: heading, Value: strconv.Itoa(len(pulls)), Detail: summary},
		Wide:  screen.WideFace{Heading: line, Rows: []screen.WidgetRow{}, Empty: "Nothing is waiting for you."},
		Lock: screen.LockFace{
			Symbol: "arrow.trianglehead.pull", Short: strconv.Itoa(len(pulls)), Heading: heading, Title: line, Inline: line,
		},
	}
	if expired {
		old := fmt.Sprintf("%s · %d open", lastKnown, len(pulls))
		face.Lock.Title, face.Lock.Inline = old, old
	}
	for _, pull := range pulls[:min(widgetRows, len(pulls))] {
		row := screen.WidgetRow{Title: fmt.Sprintf("#%d %s", pull.Number, pull.Title), Tone: secondary}
		if pull.CanMerge() && !expired {
			row.Tone = positive
		}
		face.Wide.Rows = append(face.Wide.Rows, row)
	}
	if len(pulls) > 0 {
		face.Small.Footnote, face.Lock.Detail = pulls[0].Title, pulls[0].Title
	}
	return face
}

func openPulls(count int) string {
	switch count {
	case 0:
		return "No open pull requests"
	case 1:
		return "1 open pull request"
	default:
		return strconv.Itoa(count) + " open pull requests"
	}
}
