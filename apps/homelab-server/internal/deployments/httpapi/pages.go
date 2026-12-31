package httpapi

import (
	"fmt"
	"path"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/deployments"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

const (
	positive  = "positive"
	negative  = "negative"
	warning   = "warning"
	progress  = "progress"
	secondary = "secondary"
)

type boardPage struct {
	// Wait is how many seconds to leave before the next look.
	Wait      int             `json:"wait"`
	Workflows workflowSection `json:"workflows"`
	Runs      []runRow        `json:"runs"`
	Pulls     pullSection     `json:"pulls"`
}

type workflowSection struct {
	Heading string        `json:"heading"`
	Summary string        `json:"summary"`
	Rows    []workflowRow `json:"rows"`
}

type workflowRow struct {
	Title  string `json:"title"`
	Detail string `json:"detail"`
	Status string `json:"status"`
	Tone   string `json:"tone"`
	// Active rows can pulse.
	Active bool           `json:"active"`
	URL    string         `json:"url"`
	Action *screen.Action `json:"action,omitempty"`
}

type runRow struct {
	ID     string `json:"id"`
	Title  string `json:"title"`
	Detail string `json:"detail"`
	Tone   string `json:"tone"`
	Age    string `json:"age,omitempty"`
	URL    string `json:"url"`
}

type pullSection struct {
	Heading string        `json:"heading"`
	Summary string        `json:"summary"`
	Rows    []pullRow     `json:"rows"`
	Empty   *screen.Empty `json:"empty,omitempty"`
}

type pullRow struct {
	// Path is the page of this pull request, relative to /v1.
	Path   string         `json:"path"`
	Name   string         `json:"name"`
	Title  string         `json:"title"`
	Detail string         `json:"detail"`
	Symbol string         `json:"symbol"`
	Status screen.Status  `json:"status"`
	Action *screen.Action `json:"action,omitempty"`
}

type pullPage struct {
	Title  string         `json:"title"`
	Detail string         `json:"detail"`
	Target string         `json:"target"`
	Status string         `json:"status"`
	Note   string         `json:"note,omitempty"`
	Action *screen.Action `json:"action,omitempty"`
	Link   screen.Link    `json:"link"`
	// Body is Markdown.
	Body  string `json:"body"`
	Empty string `json:"empty"`
}

// viewer is who looks, when, and at which forge.
type viewer struct {
	administrator bool
	now           time.Time
	forge         deployments.Forge
}

const (
	activeWait = 10 * time.Second
	idleWait   = 5 * time.Minute
)

func (v viewer) board(board deployments.Board) boardPage {
	wait := idleWait
	if board.Busy {
		wait = activeWait
	}
	page := boardPage{
		Wait: int(wait.Seconds()), Runs: v.history(board.Workflows), Pulls: v.pulls(board.PullRequests),
		Workflows: workflowSection{
			Heading: "Workflows", Summary: strconv.Itoa(len(board.Workflows)) + " available",
			Rows: make([]workflowRow, 0, len(board.Workflows)),
		},
	}
	for _, workflow := range board.Workflows {
		page.Workflows.Rows = append(page.Workflows.Rows, v.workflow(workflow))
	}
	return page
}

func (v viewer) workflow(workflow deployments.Workflow) workflowRow {
	name, detail := describe(workflow.File)
	status, latest := workflow.Status(), workflow.Latest()
	word, tone := words(status)
	row := workflowRow{
		Title: name, Detail: detail, Status: v.progress(workflow), Tone: tone,
		Active: status.Active(), URL: v.forge.WorkflowsURL(),
	}
	if latest != nil {
		row.URL = latest.URL
	}
	if !v.administrator {
		return row
	}
	if status.Open() && latest != nil {
		row.Action = &screen.Action{
			Label: "Cancel " + name + " run", Symbol: "stop.fill", Destructive: true,
			Path:      "deployments/runs/" + strconv.FormatInt(latest.ID, 10) + "/cancel",
			Authorize: "Cancel " + name + " Homelab",
		}
		return row
	}
	row.Action = &screen.Action{
		Label: "Run", Symbol: "play.fill", Disabled: status.Open(),
		Path:      "deployments/workflows/" + workflow.File + "/start",
		Authorize: "Run " + name + " Homelab", Spoken: "Run " + name + ". " + detail + ". Now " + word + ".",
	}
	return row
}

// progress reads "passed · 2h ago · 4m 01s" or "running · 3m 12s".
func (v viewer) progress(workflow deployments.Workflow) string {
	run := workflow.Latest()
	if run == nil {
		if workflow.Requested {
			return "start requested · waiting for " + v.forge.Name()
		}
		return "never run"
	}
	word, _ := words(run.Status)
	switch {
	case run.Status == deployments.AwaitingApproval:
		return word + " · plan ready"
	case run.Started.IsZero():
		return word
	case run.Status.Active():
		return word + " · " + duration(run.Duration(v.now))
	default:
		ended := run.Finished
		if ended.IsZero() {
			ended = run.Started
		}
		return word + " · " + ago(ended, v.now) + " · " + duration(run.Duration(v.now))
	}
}

// history lists the runs of every workflow together, newest first.
func (v viewer) history(workflows []deployments.Workflow) []runRow {
	type entry struct {
		name string
		deployments.Run
	}
	var entries []entry
	for _, workflow := range workflows {
		name, _ := describe(workflow.File)
		for _, run := range workflow.Runs {
			entries = append(entries, entry{name, run})
		}
	}
	slices.SortStableFunc(entries, func(a, b entry) int { return b.Started.Compare(a.Started) })
	rows := make([]runRow, 0, len(entries))
	for _, run := range entries {
		word, tone := words(run.Status)
		row := runRow{ID: strconv.FormatInt(run.ID, 10), Title: run.name, Detail: word, Tone: tone, URL: run.URL}
		if !run.Started.IsZero() {
			row.Age = ago(run.Started, v.now)
			if !run.Status.Open() {
				row.Detail += " · " + duration(run.Duration(v.now))
			}
		}
		rows = append(rows, row)
	}
	return rows
}

func (v viewer) pulls(pulls []deployments.PullRequest) pullSection {
	section := pullSection{Heading: "Pull requests", Rows: make([]pullRow, 0, len(pulls))}
	ready := 0
	for _, pull := range pulls {
		if pull.CanMerge() {
			ready++
		}
		number := strconv.Itoa(pull.Number)
		section.Rows = append(section.Rows, pullRow{
			Path: "deployments/pulls/" + number, Name: "Pull request #" + number, Title: pull.Title,
			Detail: v.credit(pull), Symbol: symbol(pull), Status: readiness(pull), Action: v.merge(pull, "Merge"),
		})
	}
	section.Summary = fmt.Sprintf("%d open · %d ready", len(pulls), ready)
	if len(pulls) == 0 {
		section.Empty = &screen.Empty{
			Title: "No open pull requests", Message: v.forge.Name() + " reports no open pull requests.",
			Symbol: "checkmark.circle",
		}
	}
	return section
}

func (v viewer) credit(pull deployments.PullRequest) string {
	return fmt.Sprintf("#%d · %s · %s", pull.Number, pull.Author, ago(pull.Created, v.now))
}

// merge is nil when this person can't merge it now.
func (v viewer) merge(pull deployments.PullRequest, label string) *screen.Action {
	if !v.administrator || !pull.CanMerge() {
		return nil
	}
	number := strconv.Itoa(pull.Number)
	return &screen.Action{
		Label: label, Symbol: "arrow.triangle.merge", Path: "deployments/pulls/" + number + "/merge",
		Authorize: "Squash merge #" + number + ". This deploys.",
		Spoken:    "Squash merge #" + number + ". Starts deployment.",
	}
}

func (v viewer) pull(pull deployments.Description) pullPage {
	page := pullPage{
		Title: pull.Title, Detail: v.credit(pull.PullRequest), Target: "Target: " + pull.Base,
		Action: v.merge(pull.PullRequest, "Squash merge #"+strconv.Itoa(pull.Number)),
		Link:   screen.Link{Label: "Open on " + v.forge.Name(), Symbol: "arrow.up.right", URL: pull.URL},
		Body:   strings.TrimSpace(pull.Body), Empty: "No description provided",
	}
	switch {
	case pull.Closed:
		page.Status = "This pull request is no longer open."
	case pull.Draft:
		page.Status = "Draft"
	case pull.Readiness == deployments.Mergeable:
		page.Status = "Ready to merge"
		page.Note = "A squash merge starts Update Homelab on " + pull.Base + "."
	case pull.Readiness == deployments.Conflicting:
		page.Status = "Conflicts prevent merge"
	default:
		page.Status = v.forge.Name() + " is checking merge readiness"
	}
	return page
}

func readiness(pull deployments.PullRequest) screen.Status {
	switch {
	case pull.Draft:
		return screen.Status{Label: "Draft", Tone: secondary}
	case pull.Readiness == deployments.Mergeable:
		return screen.Status{Label: "Ready", Tone: positive}
	case pull.Readiness == deployments.Conflicting:
		return screen.Status{Label: "Conflicts", Tone: warning}
	default:
		return screen.Status{Label: "Waiting", Tone: secondary}
	}
}

func symbol(pull deployments.PullRequest) string {
	switch {
	case pull.Draft:
		return "circle.dashed"
	case pull.Readiness == deployments.Conflicting:
		return "exclamationmark.triangle"
	default:
		return "arrow.trianglehead.pull"
	}
}

// describe names the workflows of this homelab. Another one goes by its file.
func describe(file string) (name, detail string) {
	switch file {
	case "update.yml":
		return "Update", "Ansible across all hosts"
	case "terraform.yml":
		return "Terraform", "Plan and apply all three roots"
	case "clean.yml":
		return "Clean", "Prune Docker and system files"
	default:
		return strings.TrimSuffix(file, path.Ext(file)), file
	}
}

func words(status deployments.Status) (word, tone string) {
	switch status {
	case deployments.Queued:
		return "queued", progress
	case deployments.Running:
		return "running", progress
	case deployments.AwaitingApproval:
		return "awaiting approval", warning
	case deployments.Succeeded:
		return "passed", positive
	case deployments.Failed:
		return "failed", negative
	case deployments.Cancelled:
		return "cancelled", secondary
	case deployments.Never:
	}
	return "never run", secondary
}

// ago is coarse, because it answers "recently or not".
func ago(moment, now time.Time) string {
	const day = 24 * time.Hour
	switch past := now.Sub(moment); {
	case past < time.Minute:
		return "just now"
	case past < time.Hour:
		return strconv.Itoa(int(past.Minutes())) + "m ago"
	case past < day:
		return strconv.Itoa(int(past.Hours())) + "h ago"
	default:
		return strconv.Itoa(int(past/day)) + "d ago"
	}
}

func duration(length time.Duration) string {
	const minute = 60
	seconds := int(length.Seconds())
	if seconds < minute {
		return strconv.Itoa(seconds) + "s"
	}
	return fmt.Sprintf("%dm %02ds", seconds/minute, seconds%minute)
}
