package httpapi

import (
	"fmt"
	"math"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/health"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

const (
	windowParameter = "window"
	positive        = "positive"
	negative        = "negative"
	warning         = "warning"
	unknown         = "secondary"
	noReading       = "—"
)

type overviewPage struct {
	Range screen.Filter `json:"range"`
	// Updated is in Unix seconds, so that the app can keep saying how long ago it was.
	Updated int64         `json:"updated"`
	Tiles   []screen.Tile `json:"tiles"`
	// Notice explains missing service readings.
	Notice string        `json:"notice,omitempty"`
	Hosts  *hostSection  `json:"hosts,omitempty"`
	Empty  *screen.Empty `json:"empty,omitempty"`
}

type hostSection struct {
	Heading string    `json:"heading"`
	Rows    []hostRow `json:"rows"`
}

type hostRow struct {
	Name   string         `json:"name"`
	Detail string         `json:"detail"`
	Status status         `json:"status"`
	Trend  []screen.Point `json:"trend"`
}

type status = screen.Status

type hostPage struct {
	Updated int64 `json:"updated"`
	// Empty replaces everything else when the host is unknown.
	Empty    *screen.Empty   `json:"empty,omitempty"`
	Summary  *hostSummary    `json:"summary,omitempty"`
	History  *historySection `json:"history,omitempty"`
	Services *serviceSection `json:"services,omitempty"`
}

type hostSummary struct {
	Title  string `json:"title"`
	Detail string `json:"detail"`
	Tone   string `json:"tone"`
}

type historySection struct {
	Heading string        `json:"heading"`
	Detail  string        `json:"detail"`
	Tiles   []screen.Tile `json:"tiles"`
}

type serviceSection struct {
	Heading string        `json:"heading"`
	Title   string        `json:"title"`
	Status  status        `json:"status"`
	Rows    []serviceRow  `json:"rows"`
	Empty   *screen.Empty `json:"empty,omitempty"`
}

type serviceRow struct {
	Name   string `json:"name"`
	Status status `json:"status"`
}

func presentOverview(report health.Report, _ string, now time.Time) overviewPage {
	page := overviewPage{
		Range: presentRange(report.Window), Updated: now.Unix(),
		Tiles: []screen.Tile{}, Notice: report.Services.Problem,
	}
	if len(report.Hosts) == 0 && len(report.Services.List) == 0 {
		if page.Notice == "" {
			page.Empty = &screen.Empty{
				Title: "No health data", Message: "There are no readings from any host or service.", Symbol: "tray",
			}
		}
		return page
	}
	page.Tiles = []screen.Tile{
		servicesTile(report.Services.List), hostsTile(report.Hosts),
		peakTile("Peak memory", health.Memory, report), peakTile("Peak disk", health.Disk, report),
	}
	section := hostSection{Heading: "Hosts", Rows: make([]hostRow, 0, len(report.Hosts))}
	for _, host := range report.Hosts {
		section.Rows = append(section.Rows, presentRow(host))
	}
	page.Hosts = &section
	return page
}

func presentRange(selected health.Window) screen.Filter {
	filter := screen.Filter{Name: windowParameter, Label: "Range", Selected: string(selected)}
	for _, window := range health.Windows {
		short, spoken := windowLabels(window)
		filter.Options = append(filter.Options, screen.Option{Value: string(window), Label: short, Spoken: spoken})
	}
	return filter
}

func windowLabels(window health.Window) (short, spoken string) {
	switch window {
	case health.Hour:
		return "1h", "Last hour"
	case health.Day:
		return "24h", "Last 24 hours"
	case health.Week:
		return "7d", "Last 7 days"
	case health.SixHours:
	}
	return "6h", "Last 6 hours"
}

func servicesTile(services []health.Service) screen.Tile {
	tile := screen.Tile{
		Title: "Services unavailable", Value: noReading, Symbol: "square.stack.3d.up", Tone: "services",
	}
	if len(services) == 0 {
		return tile
	}
	down := health.Down(services)
	tile.Title, tile.Value = "Services up", fraction(len(services)-down, len(services))
	if down > 0 {
		tile.Alert = negative
	}
	return tile
}

func hostsTile(hosts []health.Host) screen.Tile {
	reporting, strained := 0, false
	for _, host := range hosts {
		if host.Reporting() {
			reporting++
		}
		strained = strained || host.Severity() != health.Nominal
	}
	tile := screen.Tile{
		Title: "Hosts reporting", Value: fraction(reporting, len(hosts)), Symbol: "server.rack", Tone: "hosts",
	}
	if strained {
		tile.Alert = warning
	}
	return tile
}

func peakTile(title string, kind health.Kind, report health.Report) screen.Tile {
	tile := metricTile(kind, report.Peak(kind))
	tile.Title = title
	return tile
}

func metricTile(kind health.Kind, current *float64) screen.Tile {
	tile := screen.Tile{Title: title(kind), Value: reading(kind, current), Symbol: symbol(kind), Tone: string(kind)}
	if current != nil {
		tile.Alert = alert(kind.Severity(*current))
	}
	return tile
}

func presentRow(host health.Host) hostRow {
	row := hostRow{
		Name:   host.Name,
		Detail: pressure(host),
		Status: status{Label: "No data", Tone: unknown},
		Trend:  points(host.Metrics[health.CPU]),
	}
	if row.Detail == "" {
		cpu, memory := host.Metrics[health.CPU].Current, host.Metrics[health.Memory].Current
		row.Detail = "CPU " + reading(health.CPU, cpu) + " · Memory " + reading(health.Memory, memory)
	}
	if host.Reporting() {
		row.Status = map[health.Severity]status{
			health.Nominal:  {Label: "Healthy", Tone: positive},
			health.Warning:  {Label: "Warning", Tone: warning},
			health.Critical: {Label: "Critical", Tone: negative},
		}[host.Severity()]
	}
	return row
}

func presentHost(report health.Report, name string, now time.Time) hostPage {
	page := hostPage{Updated: now.Unix()}
	host, known := report.Host(name)
	if !known {
		page.Empty = &screen.Empty{
			Title: "Host unavailable", Message: "There is no current health data for " + name + ".", Symbol: "server.rack",
		}
		return page
	}
	page.Summary = summarize(host)
	short, _ := windowLabels(report.Window)
	page.History = &historySection{Heading: "Resource history", Detail: short + " · current"}
	for _, kind := range health.Kinds {
		tile := metricTile(kind, host.Metrics[kind].Current)
		tile.Trend = &screen.Trend{Points: points(host.Metrics[kind]), Empty: "No history for this range"}
		page.History.Tiles = append(page.History.Tiles, tile)
	}
	page.Services = presentServices(report, name)
	return page
}

func summarize(host health.Host) *hostSummary {
	if !host.Reporting() {
		return &hostSummary{Title: "No readings available", Detail: "Waiting for host metrics", Tone: unknown}
	}
	switch host.Severity() {
	case health.Critical:
		return &hostSummary{Title: "Critical readings", Detail: pressure(host), Tone: negative}
	case health.Warning:
		return &hostSummary{Title: "Resource warning", Detail: pressure(host), Tone: warning}
	case health.Nominal:
	}
	return &hostSummary{Title: "Host healthy", Detail: "Reporting now", Tone: positive}
}

func presentServices(report health.Report, host string) *serviceSection {
	section := &serviceSection{
		Heading: "Services", Title: host, Status: status{Label: "No readings", Tone: unknown}, Rows: []serviceRow{},
	}
	if report.Services.Problem != "" {
		section.Empty = &screen.Empty{
			Title: "Service readings unavailable", Message: report.Services.Problem, Symbol: "tray",
		}
		return section
	}
	services := report.ServicesOn(host)
	for _, service := range services {
		row := serviceRow{Name: service.Name, Status: status{Label: "Up", Tone: positive}}
		if !service.Up {
			row.Status = status{Label: "Down", Tone: negative}
		}
		section.Rows = append(section.Rows, row)
	}
	if down := health.Down(services); down > 0 {
		section.Status = status{Label: strconv.Itoa(down) + " down", Tone: negative}
	} else if len(services) > 0 {
		section.Status = status{Label: "All up", Tone: positive}
	}
	return section
}

// pressure explains every reading that needs attention. It is empty when none does.
func pressure(host health.Host) string {
	var parts []string
	for _, kind := range health.Kinds {
		current := host.Metrics[kind].Current
		if current == nil {
			continue
		}
		limits := kind.Thresholds()
		level, limit := "warning", limits.Warning
		switch kind.Severity(*current) {
		case health.Nominal:
			continue
		case health.Critical:
			level, limit = "critical", limits.Critical
		case health.Warning:
		}
		name := map[health.Kind]string{health.Disk: "Root disk", health.Load: "1-minute load"}[kind]
		if name == "" {
			name = title(kind)
		}
		parts = append(parts, fmt.Sprintf("%s %s (%s at %s)", name, format(kind, *current), level, format(kind, limit)))
	}
	return strings.Join(parts, " · ")
}

func alert(severity health.Severity) string {
	switch severity {
	case health.Critical:
		return negative
	case health.Warning:
		return warning
	case health.Nominal:
	}
	return ""
}

func title(kind health.Kind) string {
	switch kind {
	case health.CPU:
		return "CPU"
	case health.Memory:
		return "Memory"
	case health.Disk:
		return "Disk"
	case health.Load:
	}
	return "Load"
}

func symbol(kind health.Kind) string {
	switch kind {
	case health.CPU:
		return "cpu"
	case health.Memory:
		return "memorychip"
	case health.Disk:
		return "internaldrive"
	case health.Load:
	}
	return "gauge.with.dots.needle.50percent"
}

func reading(kind health.Kind, current *float64) string {
	if current == nil {
		return noReading
	}
	return format(kind, *current)
}

func format(kind health.Kind, value float64) string {
	if kind == health.Load {
		return strconv.FormatFloat(value, 'f', 2, 64)
	}
	return strconv.Itoa(int(math.Round(value*100))) + "%"
}

func fraction(part, whole int) string { return strconv.Itoa(part) + "/" + strconv.Itoa(whole) }

func points(metric health.Metric) []screen.Point {
	result := make([]screen.Point, 0, len(metric.Points))
	for _, point := range metric.Points {
		result = append(result, screen.Point(point))
	}
	return result
}
