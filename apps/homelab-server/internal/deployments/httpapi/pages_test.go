package httpapi

import (
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/deployments"
)

type hub struct{ deployments.Forge }

func (hub) Name() string         { return "Hub" }
func (hub) WorkflowsURL() string { return "https://example.org/actions" }

var now = time.Unix(1_000_000, 0)

func ran(id int64, status deployments.Status, before, length time.Duration) deployments.Run {
	started := now.Add(-before)
	return deployments.Run{ID: id, Status: status, URL: "run", Started: started, Finished: started.Add(length)}
}

func TestBoard(test *testing.T) {
	board := deployments.Board{Busy: true, Workflows: []deployments.Workflow{
		{File: "update.yml", Runs: []deployments.Run{ran(9, deployments.Succeeded, 2*time.Hour+4*time.Minute, 241*time.Second)}},
		{File: "terraform.yml", Runs: []deployments.Run{ran(8, deployments.Running, 192*time.Second, 0)}},
		{File: "clean.yml", Requested: true},
		{File: "other.yaml"},
		{File: "gate.yml", Runs: []deployments.Run{ran(7, deployments.AwaitingApproval, 72*time.Hour, 0)}},
	}}
	page := viewer{true, now, hub{}}.board(board)
	rows := page.Workflows.Rows
	for index, want := range []struct{ title, status, tone, path string }{
		{"Update", "passed · 1h ago · 4m 01s", positive, "deployments/workflows/update.yml/start"},
		{"Terraform", "running · 3m 12s", progress, "deployments/runs/8/cancel"},
		{"Clean", "start requested · waiting for Hub", progress, "deployments/workflows/clean.yml/start"},
		{"other", "never run", secondary, "deployments/workflows/other.yaml/start"},
		{"gate", "awaiting approval · plan ready", warning, "deployments/runs/7/cancel"},
	} {
		row := rows[index]
		if row.Title != want.title || row.Status != want.status || row.Tone != want.tone || row.Action.Path != want.path {
			test.Errorf("%+v %+v", row, row.Action)
		}
	}
	if !rows[2].Action.Disabled || rows[2].URL != "https://example.org/actions" || page.Wait != 10 {
		test.Errorf("%+v", rows[2])
	}
	if runs := page.Runs; len(runs) != 3 || runs[0].Title != "Terraform" || runs[0].Detail != "running" ||
		runs[1].Detail != "passed · 4m 01s" || runs[1].Age != "2h ago" || runs[2].Age != "3d ago" {
		test.Errorf("%+v", runs)
	}
	if page.Pulls.Empty == nil || page.Pulls.Summary != "0 open · 0 ready" {
		test.Errorf("%+v", page.Pulls)
	}
	if row := (viewer{false, now, hub{}}).board(board).Workflows.Rows[0]; row.Action != nil {
		test.Error("a member can run a workflow")
	}
}

func TestPullRequests(test *testing.T) {
	ready := deployments.PullRequest{
		Number: 5, Title: "Update images", Author: "renovate", Readiness: deployments.Mergeable, Created: now,
	}
	draft, conflicting, waiting, closed := ready, ready, ready, ready
	draft.Draft, closed.Closed = true, true
	conflicting.Readiness, waiting.Readiness = deployments.Conflicting, deployments.Unknown
	admin := viewer{true, now, hub{}}
	section := admin.pulls([]deployments.PullRequest{ready, draft, conflicting, waiting})
	if section.Summary != "4 open · 1 ready" || section.Rows[0].Detail != "#5 · renovate · just now" {
		test.Errorf("%+v", section)
	}
	for index, want := range []string{"Ready", "Draft", "Conflicts", "Waiting"} {
		if row := section.Rows[index]; row.Status.Label != want || (row.Action != nil) != (index == 0) {
			test.Errorf("%+v", row)
		}
	}
	for status, pull := range map[string]deployments.PullRequest{
		"Ready to merge": ready, "Draft": draft, "Conflicts prevent merge": conflicting,
		"Hub is checking merge readiness": waiting, "This pull request is no longer open.": closed,
	} {
		page := admin.pull(deployments.Description{PullRequest: pull, Base: "main"})
		if page.Status != status || (page.Action != nil) != pull.CanMerge() {
			test.Errorf("%+v", page)
		}
	}
	if (viewer{false, now, hub{}}).pull(deployments.Description{PullRequest: ready}).Action != nil {
		test.Error("a member can merge")
	}
}
