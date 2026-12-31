package httpapi

import (
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/health"
)

func measured(name string, kind health.Kind, value float64) health.Host {
	return health.Host{Name: name, Metrics: map[health.Kind]health.Metric{kind: {Current: &value}}}
}

func TestHomeSummary(test *testing.T) {
	fine, strained := measured("Docker", health.CPU, 0.2), measured("Media One", health.Memory, 0.92)
	silent := health.Host{Name: "Spare"}
	online := health.Service{Name: "plex", Host: "Media One", Up: true}
	down := health.Service{Name: "grafana", Host: "Docker"}
	for _, example := range []struct {
		hosts                           []health.Host
		services                        []health.Service
		headline, hosted, served, opens string
	}{
		{[]health.Host{fine}, []health.Service{online}, "", "Healthy", "All up", ""},
		{
			[]health.Host{fine, strained},
			[]health.Service{online},
			"1 host needs attention",
			"1 needs attention", "All up", "homelab://host?name=Media%20One",
		},
		{
			[]health.Host{strained},
			[]health.Service{online, down},
			"1 service needs attention",
			"1 needs attention", "1 needs attention", "homelab://logs?host=Docker",
		},
		{[]health.Host{fine, silent}, []health.Service{online}, "Host readings incomplete", "1 not reporting", "All up", ""},
		{[]health.Host{fine}, nil, "Services unavailable", "Healthy", "Unavailable", ""},
		{nil, nil, "Health status unavailable", "Unavailable", "Unavailable", ""},
	} {
		summary := summarizeReport(health.Report{Hosts: example.hosts, Services: health.Services{List: example.services}})
		opens := ""
		if len(summary.Alerts) > 0 {
			opens = summary.Alerts[0].Opens
		}
		if summary.Headline != example.headline || summary.Tiles[0].Detail != example.hosted ||
			summary.Tiles[1].Detail != example.served || opens != example.opens {
			test.Errorf("%+v", summary)
		}
	}
	critical := summarizeReport(health.Report{Hosts: []health.Host{strained}})
	if critical.Tiles[0].Alert != negative || critical.Alerts[0].Detail != "Memory 92% (critical at 90%)" {
		test.Errorf("%+v", critical)
	}
}

func TestServicesWidget(test *testing.T) {
	online := health.Service{Name: "plex", Host: "Media", Up: true}
	down := health.Service{Name: "grafana", Host: "Docker"}
	healthy := servicesFace(health.Services{List: []health.Service{online, online}}, false)
	if healthy.Small.Value != "2/2" || healthy.Small.Detail != "all up" || healthy.Lock.Inline != "2 services up" ||
		len(healthy.Wide.Rows) != 1 || healthy.Wide.Rows[0].Detail != "2" {
		test.Errorf("%+v", healthy)
	}
	broken := servicesFace(health.Services{List: []health.Service{down, online}}, false)
	if broken.Tone != negative || broken.Small.Footnote != "grafana" || broken.Lock.Detail != "grafana · Docker" ||
		broken.Lock.Title != "1 of 2 down" || len(broken.Wide.Rows) != 1 {
		test.Errorf("%+v", broken)
	}
	expired := servicesFace(health.Services{List: []health.Service{down, online}}, true)
	if expired.Tone != unknown || expired.Small.Detail != "Last known" || expired.Lock.Inline != "Last known · 1/2" ||
		expired.Wide.Rows[0].Tone != unknown {
		test.Errorf("%+v", expired)
	}
	empty := servicesFace(health.Services{Problem: "Nothing to scrape."}, false)
	if empty.Small.Title != "No reading" || empty.Small.Detail != "Nothing to scrape." || empty.Wide.Rows == nil {
		test.Errorf("%+v", empty)
	}
}
