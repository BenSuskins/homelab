package prometheus

import (
	"context"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/health"
)

// monitor adapts Prometheus to the health port. Gatus measures the services.
type monitor struct{ client }

func (monitor) Name() string { return "Prometheus" }

var problems = map[string]string{
	"scrapeFailed":       "Prometheus could not scrape Gatus.",
	"targetMissing":      "Prometheus reports no Gatus scrape target.",
	"noEndpointReadings": "Gatus has no endpoint readings.",
}

func (m monitor) Services(ctx context.Context) (health.Services, error) {
	found, err := m.snapshot(ctx, time.Now().Unix())
	if err != nil {
		return health.Services{}, err
	}
	services := health.Services{Problem: problems[found.Issue]}
	for _, entry := range found.Services {
		services.List = append(services.List, health.Service(entry))
	}
	return services, nil
}

func (m monitor) Hosts(ctx context.Context, selected health.Window) ([]health.Host, error) {
	end := time.Now().Unix()
	readings, err := m.history(ctx, windows[string(selected)], end)
	if err != nil {
		return nil, err
	}
	var hosts []health.Host
	for _, current := range latestHosts(readings, end) {
		hosts = append(hosts, health.Host{Name: current.Name, Metrics: map[health.Kind]health.Metric{
			health.CPU:    {Points: line(readings.CPU, current.Name), Current: current.CPU},
			health.Memory: {Points: line(readings.Memory, current.Name), Current: current.Memory},
			health.Disk:   {Points: line(readings.Disk, current.Name), Current: current.Disk},
			health.Load:   {Points: line(readings.Load, current.Name), Current: current.Load},
		}})
	}
	return hosts, nil
}

func line(lines []series, host string) []health.Point {
	for _, entry := range lines {
		if entry.Labels["host"] != host {
			continue
		}
		points := make([]health.Point, 0, len(entry.Points))
		for _, reading := range entry.Points {
			points = append(points, health.Point(reading))
		}
		return points
	}
	return nil
}
