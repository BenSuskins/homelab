package prometheus

import (
	"context"
	"net/url"
	"sort"
	"strconv"
)

type series struct {
	Host   string
	Points []point
}
type host struct {
	Name                    string
	CPU, Memory, Disk, Load *float64
}

type history struct{ CPU, Memory, Disk, Load []series }

func (provider client) history(ctx context.Context, selected window, end int64) (history, error) {
	params := url.Values{
		"start": {strconv.FormatInt(end-selected.duration, 10)},
		"end":   {strconv.FormatInt(end, 10)},
		"step":  {strconv.FormatInt(selected.step, 10)},
	}
	var result history
	for _, metric := range []string{"cpu", "memory", "disk", "load"} {
		expression := metrics[metric]
		if metric == "cpu" {
			expression = `1 - avg by (host) (rate(node_cpu_seconds_total{mode="idle"}[` + selected.rate + `]))`
		}
		params.Set("query", expression)
		samples, err := provider.fetch(ctx, "query_range", params)
		if err != nil {
			return history{}, err
		}
		lines := historySeries(samples)
		switch metric {
		case "cpu":
			result.CPU = lines
		case "memory":
			result.Memory = lines
		case "disk":
			result.Disk = lines
		case "load":
			result.Load = lines
		}
	}
	return result, nil
}

func historySeries(samples []sample) []series {
	lines := make([]series, 0, len(samples))
	for _, entry := range samples {
		points := make([]point, 0, len(entry.Values))
		for _, pair := range entry.Values {
			if value, ok := reading(pair); ok {
				points = append(points, value)
			}
		}
		lines = append(lines, series{entry.Metric["host"], points})
	}
	return lines
}

// Keep older readings in charts without reporting them as current values.
func latestHosts(history history, end int64) []host {
	names := map[string]bool{}
	latest := func(lines []series) map[string]*float64 {
		readings := make(map[string]*float64)
		for _, line := range lines {
			name := line.Host
			if name == "" {
				continue
			}
			names[name] = true
			if len(line.Points) == 0 {
				continue
			}
			last := line.Points[len(line.Points)-1]
			if float64(end)-last.Date <= 1 {
				readings[name] = &last.Value
			}
		}
		return readings
	}
	cpu, memory, disk, load := latest(
		history.CPU,
	), latest(
		history.Memory,
	), latest(
		history.Disk,
	), latest(
		history.Load,
	)
	rows := make([]host, 0, len(names))
	for name := range names {
		rows = append(
			rows,
			host{Name: name, CPU: cpu[name], Memory: memory[name], Disk: disk[name], Load: load[name]},
		)
	}
	sort.Slice(rows, func(first, second int) bool { return rows[first].Name < rows[second].Name })
	return rows
}
