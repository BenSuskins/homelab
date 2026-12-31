package httpapi

import (
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/deployments"
)

func boardOf(statuses ...deployments.Status) deployments.Board {
	var board deployments.Board
	for index, file := range []string{"update.yml", "terraform.yml", "clean.yml"}[:len(statuses)] {
		board.Workflows = append(board.Workflows, deployments.Workflow{File: file, Runs: []deployments.Run{
			ran(int64(index+1), statuses[index], 2*time.Hour, 4*time.Minute),
		}})
	}
	return board
}

func TestHomeSummary(test *testing.T) {
	look := viewer{now: now, forge: hub{}}
	board := boardOf(deployments.Failed, deployments.Succeeded, deployments.Failed)
	board.PullRequests = []deployments.PullRequest{{Readiness: deployments.Mergeable}, {Draft: true}}
	summary := look.summarize(board)
	if summary.Headline != "2 workflows need attention" || summary.Alerts[0].Title != "Update failed" ||
		summary.Alerts[0].Detail != "failed · 1h ago · 4m 00s" || summary.Tiles[0].Value != "2" ||
		summary.Tiles[0].Detail != "1 ready" {
		test.Errorf("%+v", summary)
	}
	if summary := look.summarize(boardOf(deployments.Succeeded)); summary.Headline != "" || summary.Alerts != nil {
		test.Errorf("%+v", summary)
	}
}

func TestWorkflowWidget(test *testing.T) {
	const passed, running, failed = deployments.Succeeded, deployments.Running, deployments.Failed
	for _, example := range []struct {
		board                                        deployments.Board
		heading, title, detail, short, inline, tones string
	}{
		{boardOf(passed, passed), "All green", "Update", "passed · 4m 00s", "OK", "Update · passed", positive + positive},
		{boardOf(passed, running), "Running", "Terraform", "running", "RUN", "Terraform · running", positive + progress},
		{boardOf(running, failed), "Needs attention", "Terraform", "failed · 4m 00s", "FAIL", "Terraform · failed", progress + negative},
		{
			boardOf(deployments.AwaitingApproval, passed), "Awaiting approval", "Update", "awaiting approval", "WAIT",
			"Update · awaiting approval", warning + positive,
		},
	} {
		face := workflowFace(example.board, false)
		if face.Wide.Heading != example.heading || face.Small.Title != example.title || face.Small.Detail != example.detail ||
			face.Lock.Short != example.short || face.Lock.Inline != example.inline ||
			face.Small.Bars[0]+face.Small.Bars[1] != example.tones {
			test.Errorf("%+v", face)
		}
	}
	expired := workflowFace(boardOf(failed), true)
	if expired.Tone != secondary || expired.Small.Title != "Last known · Update" || expired.Wide.Rows[0].Tone != secondary ||
		expired.Wide.Rows[0].Time != now.Add(-2*time.Hour+4*time.Minute).Unix() {
		test.Errorf("%+v", expired)
	}
	never := workflowFace(deployments.Board{Workflows: []deployments.Workflow{{File: "clean.yml"}}}, false)
	if never.Small.Detail != "never run" || never.Small.Time != 0 {
		test.Errorf("%+v", never)
	}
}

func TestPullRequestWidget(test *testing.T) {
	board := deployments.Board{PullRequests: []deployments.PullRequest{
		{Number: 9, Title: "Draft", Draft: true},
		{Number: 8, Title: "Waiting"},
		{Number: 7, Title: "Conflicts"},
		{Number: 6, Title: "Update images", Readiness: deployments.Mergeable},
	}}
	face := pullFace(board, false)
	if face.Tone != "accent" || face.Small.Value != "4" || face.Small.Detail != "1 ready" ||
		face.Small.Footnote != "Update images" || face.Wide.Heading != "4 open · 1 ready" ||
		len(face.Wide.Rows) != widgetRows || face.Wide.Rows[0].Title != "#6 Update images" ||
		face.Wide.Rows[0].Tone != positive || face.Wide.Rows[1].Title != "#9 Draft" {
		test.Errorf("%+v", face)
	}
	if expired := pullFace(board, true); expired.Lock.Inline != "Last known · 4 open" || expired.Wide.Rows[0].Tone != secondary {
		test.Errorf("%+v", expired)
	}
	if none := pullFace(deployments.Board{}, false); none.Lock.Inline != "No open pull requests" || none.Wide.Rows == nil {
		test.Errorf("%+v", none)
	}
}
