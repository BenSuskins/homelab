package httpapi

import (
	"context"
	"strconv"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/deployments"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/home"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

const (
	opensDeployments = "homelab://deployments"
	noReading        = "—"
)

// Home sums up deployments for the Home screen.
func Home(desk *deployments.Desk) home.Source { return front{desk} }

type front struct{ desk *deployments.Desk }

func (f front) Offered() bool { return f.desk.Forge() != nil }

func (f front) Read(ctx context.Context, now time.Time) (home.Summary, error) {
	forge := f.desk.Forge()
	board, err := f.desk.Read(ctx, now)
	if err != nil {
		return home.Summary{
			Tiles: []screen.Tile{pullsTile(noReading, "Unavailable")}, Headline: "Workflow status unavailable",
			Note: forge.Name() + " is unavailable.",
		}, err
	}
	return viewer{now: now, forge: forge}.summarize(board), nil
}

func (v viewer) summarize(board deployments.Board) home.Summary {
	summary := home.Summary{Changing: board.Busy, Tiles: []screen.Tile{
		pullsTile(strconv.Itoa(len(board.PullRequests)), strconv.Itoa(ready(board.PullRequests))+" ready"),
	}}
	for _, workflow := range board.Workflows {
		if workflow.Status() != deployments.Failed {
			continue
		}
		name, _ := describe(workflow.File)
		summary.Alerts = append(summary.Alerts, home.Alert{
			Title: name + " failed", Detail: v.progress(workflow), Tone: negative, Button: "Open", Opens: opensDeployments,
		})
	}
	if failed := len(summary.Alerts); failed > 0 {
		summary.Headline, summary.Tone = home.Count(failed, "workflow", "workflows"), negative
	}
	return summary
}

func pullsTile(value, detail string) screen.Tile {
	return screen.Tile{
		Title: "Pull requests", Value: value, Detail: detail, Symbol: "arrow.trianglehead.pull", Tone: "pulls",
		Opens: opensDeployments,
	}
}

func ready(pulls []deployments.PullRequest) int {
	count := 0
	for _, pull := range pulls {
		if pull.CanMerge() {
			count++
		}
	}
	return count
}
