// Package health holds what the server knows about its hosts and services, and when a reading is bad.
package health

import (
	"cmp"
	"context"
	"math"
	"slices"
)

// Kind is one thing measured on every host.
type Kind string

const (
	CPU    Kind = "cpu"
	Memory Kind = "memory"
	Disk   Kind = "disk"
	Load   Kind = "load"
)

// Kinds are in the order that people read them.
var Kinds = []Kind{CPU, Memory, Disk, Load}

type Severity int

const (
	Nominal Severity = iota
	Warning
	Critical
)

// Thresholds are the readings at which a kind needs attention. All but load are fractions.
type Thresholds struct{ Warning, Critical float64 }

func (k Kind) Thresholds() Thresholds {
	switch k {
	case CPU:
		return Thresholds{0.75, 0.9}
	case Load:
		return Thresholds{4, 8}
	case Memory, Disk:
	}
	return Thresholds{0.8, 0.9}
}

func (k Kind) Severity(value float64) Severity {
	limits := k.Thresholds()
	switch {
	case value >= limits.Critical:
		return Critical
	case value >= limits.Warning:
		return Warning
	default:
		return Nominal
	}
}

// Point is a reading at a time in Unix seconds.
type Point struct{ Date, Value float64 }

// Metric is one kind of reading on one host over a window, oldest first.
type Metric struct {
	Points []Point
	// Current is nil when the last reading is too old to describe the host now.
	Current *float64
}

type Host struct {
	Name    string
	Metrics map[Kind]Metric
}

// Reporting is false when nothing on the host has a current reading.
func (h Host) Reporting() bool {
	return slices.ContainsFunc(Kinds, func(kind Kind) bool { return h.Metrics[kind].Current != nil })
}

func (h Host) Severity() Severity {
	worst := Nominal
	for _, kind := range Kinds {
		if current := h.Metrics[kind].Current; current != nil {
			worst = max(worst, kind.Severity(*current))
		}
	}
	return worst
}

type Service struct {
	Name, Host string
	Up         bool
}

// Services is empty with a Problem when the product knows why it has no readings.
type Services struct {
	List    []Service
	Problem string
}

// Window is how far back the readings go.
type Window string

const (
	Hour     Window = "hour"
	SixHours Window = "sixHours"
	Day      Window = "day"
	Week     Window = "week"
)

// Windows are shortest first.
var Windows = []Window{Hour, SixHours, Day, Week}

// Monitor is the port for a product that watches hosts and services.
type Monitor interface {
	Name() string
	Services(ctx context.Context) (Services, error)
	Hosts(ctx context.Context, window Window) ([]Host, error)
}

// Report is everything known about the hosts and services at one time.
type Report struct {
	Window   Window
	Hosts    []Host
	Services Services
}

// Read asks for hosts and services together, so that a page never mixes two moments.
func Read(ctx context.Context, monitor Monitor, window Window) (Report, error) {
	services, err := ReadServices(ctx, monitor)
	if err != nil {
		return Report{}, err
	}
	hosts, err := monitor.Hosts(ctx, window)
	if err != nil {
		return Report{}, err
	}
	slices.SortFunc(hosts, func(left, right Host) int { return cmp.Compare(left.Name, right.Name) })
	return Report{Window: window, Hosts: hosts, Services: services}, nil
}

// ReadServices lists them by host, then name.
func ReadServices(ctx context.Context, monitor Monitor) (Services, error) {
	services, err := monitor.Services(ctx)
	slices.SortFunc(services.List, func(left, right Service) int {
		return cmp.Or(cmp.Compare(left.Host, right.Host), cmp.Compare(left.Name, right.Name))
	})
	return services, err
}

func (r Report) Host(name string) (Host, bool) {
	index := slices.IndexFunc(r.Hosts, func(host Host) bool { return host.Name == name })
	if index < 0 {
		return Host{}, false
	}
	return r.Hosts[index], true
}

// ServicesOn returns the services of one host.
func (r Report) ServicesOn(host string) []Service {
	var found []Service
	for _, service := range r.Services.List {
		if service.Host == host {
			found = append(found, service)
		}
	}
	return found
}

// Peak is the highest current reading on any host, or nil without one.
func (r Report) Peak(kind Kind) *float64 {
	var peak *float64
	for _, host := range r.Hosts {
		current := host.Metrics[kind].Current
		if current != nil && !math.IsNaN(*current) && (peak == nil || *current > *peak) {
			peak = current
		}
	}
	return peak
}

// Down counts the services that are not up.
func Down(services []Service) int {
	count := 0
	for _, service := range services {
		if !service.Up {
			count++
		}
	}
	return count
}
