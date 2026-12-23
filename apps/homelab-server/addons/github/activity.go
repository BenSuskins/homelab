package github

import (
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

var runBadges = map[string]addon.Component{
	"queued":           {Symbol: "clock", Label: "Queued", Tone: "progress"},
	"running":          {Symbol: "circle.dotted", Label: "Running", Tone: "progress"},
	"awaitingApproval": {Symbol: "pause.circle.fill", Label: "Awaiting approval", Tone: "warning"},
	"succeeded":        {Symbol: "checkmark.circle.fill", Label: "Passed", Tone: "positive"},
	"failed":           {Symbol: "xmark.circle.fill", Label: "Failed", Tone: "negative"},
	"cancelled":        {Symbol: "slash.circle", Label: "Cancelled", Tone: "secondary"},
}

func (config settings) activity(request addon.ActivityRequest) ([]addon.Activity, error) {
	provider := client{config, request.Connection}
	showDuration, set := request.Options["show_duration"].(bool)
	showDuration = showDuration || !set
	var entries []addon.Activity
	for _, workflow := range config.Workflows {
		runs, err := provider.recentRuns(request.Incoming.Context(), workflow, request.Limit)
		if err != nil {
			return nil, err
		}
		for _, entry := range runs {
			if entry.Started == nil {
				continue
			}
			entries = append(entries, entry.activity(workflow, showDuration))
		}
	}
	return entries, nil
}

func (workflow run) activity(file string, showDuration bool) addon.Activity {
	name := workflow.Name
	if name == "" {
		name = file
	}
	var detail []string
	if workflow.Title != "" && workflow.Title != name {
		detail = append(detail, workflow.Title)
	}
	if finished := workflow.finished(); showDuration && finished != nil {
		detail = append(detail, elapsed(finished.Sub(*workflow.Started)))
	}
	return addon.Activity{
		ID:     strconv.FormatInt(workflow.ID, 10),
		Time:   *workflow.Started,
		Title:  name,
		Detail: strings.Join(detail, " · "),
		Status: runBadges[workflow.status()],
	}
}

// elapsed matches the durations the app draws, such as "4m 01s".
func elapsed(duration time.Duration) string {
	total := int(max(0, duration).Seconds())
	if total < 60 {
		return fmt.Sprintf("%ds", total)
	}
	return fmt.Sprintf("%dm %02ds", total/60, total%60)
}
