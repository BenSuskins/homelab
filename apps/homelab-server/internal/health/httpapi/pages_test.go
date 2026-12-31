package httpapi

import (
	"reflect"
	"strings"
	"testing"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/health"
)

func current(values map[health.Kind]float64) map[health.Kind]health.Metric {
	metrics := map[health.Kind]health.Metric{}
	for kind, value := range values {
		metrics[kind] = health.Metric{Points: []health.Point{{Date: 1, Value: value}}, Current: &value}
	}
	return metrics
}

var report = health.Report{
	Window: health.Hour,
	Hosts: []health.Host{
		{Name: "Calm", Metrics: current(map[health.Kind]float64{health.CPU: 0.5, health.Memory: 0.25})},
		{Name: "Old", Metrics: map[health.Kind]health.Metric{health.CPU: {Points: []health.Point{{Date: 1, Value: 0.99}}}}},
		{Name: "Strained", Metrics: current(map[health.Kind]float64{
			health.CPU: 0.81, health.Memory: 0.92, health.Disk: 0.8, health.Load: 8,
		})},
	},
	Services: health.Services{List: []health.Service{
		{Name: "web", Host: "Calm", Up: true}, {Name: "db", Host: "Strained"},
	}},
}

func TestOverviewPutsWhatNeedsAttentionInWords(test *testing.T) {
	page := presentOverview(report, "", time.Unix(5, 0))
	var tiles []string
	for _, tile := range page.Tiles {
		tiles = append(tiles, strings.Join([]string{tile.Title, tile.Value, tile.Alert}, "|"))
	}
	if want := []string{
		"Services up|1/2|negative", "Hosts reporting|2/3|warning", "Peak memory|92%|negative", "Peak disk|80%|warning",
	}; !reflect.DeepEqual(tiles, want) {
		test.Error(tiles)
	}
	rows := page.Hosts.Rows
	if rows[0].Detail != "CPU 50% · Memory 25%" || rows[0].Status != (status{Label: "Healthy", Tone: positive}) {
		test.Error(rows[0])
	}
	// An old reading stays in the chart but doesn't count as current.
	if rows[1].Detail != "CPU — · Memory —" || rows[1].Status.Label != "No data" || len(rows[1].Trend) != 1 {
		test.Error(rows[1])
	}
	if want := "CPU 81% (warning at 75%) · Memory 92% (critical at 90%) · Root disk 80% (warning at 80%)" +
		" · 1-minute load 8.00 (critical at 8.00)"; rows[2].Detail != want || rows[2].Status.Label != "Critical" {
		test.Error(rows[2])
	}
}

func TestOverviewWithoutReadingsSaysWhy(test *testing.T) {
	if page := presentOverview(health.Report{}, "", time.Now()); page.Empty == nil || page.Hosts != nil {
		test.Errorf("%+v", page)
	}
	broken := health.Report{Services: health.Services{Problem: "It broke."}}
	if page := presentOverview(broken, "", time.Now()); page.Empty != nil || page.Notice != "It broke." {
		test.Errorf("%+v", page)
	}
	// Hosts still show when only the services are missing.
	broken.Hosts = report.Hosts
	page := presentOverview(broken, "", time.Now())
	if page.Hosts == nil || page.Tiles[0].Title != "Services unavailable" || page.Tiles[0].Value != noReading {
		test.Errorf("%+v", page)
	}
}

func TestHostPage(test *testing.T) {
	page := presentHost(report, "Strained", time.Now())
	if page.Summary.Title != "Critical readings" || page.History.Detail != "1h · current" || len(page.History.Tiles) != 4 {
		test.Errorf("%+v %+v", page.Summary, page.History)
	}
	if page.Services.Status != (status{Label: "1 down", Tone: negative}) || page.Services.Rows[0].Status.Label != "Down" {
		test.Errorf("%+v", page.Services)
	}
	if page := presentHost(report, "Calm", time.Now()); page.Services.Status.Label != "All up" ||
		page.Summary.Detail != "Reporting now" {
		test.Errorf("%+v", page)
	}
	if page := presentHost(report, "Old", time.Now()); page.Services.Status.Label != "No readings" ||
		page.Summary.Title != "No readings available" {
		test.Errorf("%+v", page)
	}
	if page := presentHost(report, "Gone", time.Now()); page.Empty == nil || page.Summary != nil {
		test.Errorf("%+v", page)
	}
}
