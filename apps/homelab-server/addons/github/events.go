package github

import (
	"errors"
	"net/http"
	"strconv"

	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

const deployment = "deployment"

// Workflows send GitHub's own job.status words, and "running" when they start.
var deploymentStatuses = map[string]addon.Component{
	"running":   {Symbol: "circle.dotted", Label: "Running", Tone: "progress"},
	"success":   {Symbol: "checkmark.circle.fill", Label: "Passed", Tone: "positive"},
	"failure":   {Symbol: "xmark.circle.fill", Label: "Failed", Tone: "negative"},
	"cancelled": {Symbol: "slash.circle", Label: "Cancelled", Tone: "secondary"},
}

func deploymentEvents() *addon.Events {
	return &addon.Events{
		Types: []addon.EventType{{Name: deployment, Symbol: "shippingbox"}},
		Read:  readDeployment,
	}
}

// readDeployment gives each workflow run one row, which its later messages update.
func readDeployment(request *http.Request) ([]addon.Event, error) {
	if err := request.ParseForm(); err != nil {
		return nil, errors.New("deployment message is not a form")
	}
	run, err := strconv.ParseInt(request.PostForm.Get("run"), 10, 64)
	status, known := deploymentStatuses[request.PostForm.Get("status")]
	workflow := request.PostForm.Get("workflow")
	if err != nil || run <= 0 || !known || workflow == "" {
		return nil, errors.New("deployment message needs a run, a workflow and a known status")
	}
	return []addon.Event{{
		Key:    strconv.FormatInt(run, 10),
		Type:   deployment,
		Title:  workflow,
		Detail: request.PostForm.Get("detail"),
		Status: status,
	}}, nil
}
