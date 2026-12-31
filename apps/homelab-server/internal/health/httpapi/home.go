package httpapi

import (
	"context"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/health"
	"github.com/BenSuskins/homelab/apps/homelab-server/internal/home"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

const (
	unavailable = "Unavailable"
	opensHealth = "homelab://health"
)

// Home sums up health for the Home screen.
func Home(products *health.Products) home.Source { return front{products} }

type front struct{ products *health.Products }

func (f front) Offered() bool { return f.products.Monitor() != nil }

func (f front) Read(ctx context.Context, _ time.Time) (home.Summary, error) {
	monitor := f.products.Monitor()
	// The shortest window is the least work, and Home shows no charts.
	report, err := health.Read(ctx, monitor, health.Hour)
	summary := summarizeReport(report)
	if err != nil {
		summary.Note = monitor.Name() + " is unavailable."
	}
	return summary, err
}

func summarizeReport(report health.Report) home.Summary {
	summary := home.Summary{
		Tiles: []screen.Tile{homeHosts(report.Hosts), homeServices(report.Services.List)}, Note: report.Services.Problem,
	}
	var strained []home.Alert
	silent := 0
	for _, host := range report.Hosts {
		if !host.Reporting() {
			silent++
		} else if host.Severity() != health.Nominal {
			strained = append(strained, home.Alert{
				Title: host.Name, Detail: pressure(host), Tone: alert(host.Severity()), Button: "Details",
				Opens: opensAt("host?name=", host.Name),
			})
		}
	}
	for _, service := range report.Services.List {
		if !service.Up {
			summary.Alerts = append(summary.Alerts, home.Alert{
				Title: service.Name + " is down", Detail: service.Host, Tone: negative, Button: "Logs",
				Opens: opensAt("logs?host=", service.Host),
			})
		}
	}
	down := len(summary.Alerts)
	// The worst kind comes first, and names the whole summary.
	summary.Alerts = append(summary.Alerts, strained...)
	switch {
	case down > 0:
		summary.Headline, summary.Tone = home.Count(down, "service", "services"), negative
	case len(strained) > 0:
		summary.Headline, summary.Tone = home.Count(len(strained), "host", "hosts"), warning
	case len(report.Hosts) == 0 && len(report.Services.List) == 0:
		summary.Headline = "Health status unavailable"
	case len(report.Hosts) == 0 || silent > 0:
		summary.Headline = "Host readings incomplete"
	case len(report.Services.List) == 0:
		summary.Headline = "Services unavailable"
	}
	return summary
}

func homeHosts(hosts []health.Host) screen.Tile {
	tile := hostsTile(hosts)
	tile.Title, tile.Opens = "Hosts", opensHealth
	if len(hosts) == 0 {
		tile.Value, tile.Detail = noReading, unavailable
		return tile
	}
	strained, silent := 0, 0
	for _, host := range hosts {
		if !host.Reporting() {
			silent++
			continue
		}
		if host.Severity() != health.Nominal {
			strained++
		}
		if host.Severity() == health.Critical {
			tile.Alert = negative
		}
	}
	switch {
	case strained > 0:
		tile.Detail = needAttention(strained)
	case silent > 0:
		tile.Detail, tile.Alert = strconv.Itoa(silent)+" not reporting", warning
	default:
		tile.Detail = "Healthy"
	}
	return tile
}

func homeServices(services []health.Service) screen.Tile {
	tile := servicesTile(services)
	tile.Title, tile.Opens = "Services", opensHealth
	switch down := health.Down(services); {
	case len(services) == 0:
		tile.Detail = unavailable
	case down > 0:
		tile.Detail = needAttention(down)
	default:
		tile.Detail = "All up"
	}
	return tile
}

// opensAt escapes spaces as %20, because the app reads a plus sign as itself.
func opensAt(place, name string) string {
	return "homelab://" + place + strings.ReplaceAll(url.QueryEscape(name), "+", "%20")
}

// needAttention fits on one line of a tile.
func needAttention(count int) string {
	if count == 1 {
		return "1 needs attention"
	}
	return strconv.Itoa(count) + " need attention"
}
