package prometheus

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"math"
	"net/http"
	"net/url"
	"sort"
	"strconv"
)

type sample struct {
	Metric map[string]string
	Value  []json.RawMessage
	Values [][]json.RawMessage
}

type point struct {
	Date  float64 `json:"date"`
	Value float64 `json:"value"`
}

func reading(pair []json.RawMessage) (point, bool) {
	var timestamp float64
	var raw string
	if len(pair) != 2 || json.Unmarshal(pair[0], &timestamp) != nil || json.Unmarshal(pair[1], &raw) != nil {
		return point{}, false
	}
	value, err := strconv.ParseFloat(raw, 64)
	if err != nil || math.IsNaN(value) || math.IsInf(value, 0) {
		return point{}, false
	}
	return point{timestamp, value}, true
}

func (provider client) fetch(ctx context.Context, route string, params url.Values) ([]sample, error) {
	endpoint := provider.Origin + "/api/v1/" + route + "?" + params.Encode()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return nil, err
	}
	response, err := provider.Transport.RoundTrip(request)
	if err != nil {
		return nil, err
	}
	defer func() {
		if err := response.Body.Close(); err != nil {
			slog.Error("Failed to close connection")
		}
	}()
	var payload struct {
		Status string
		Data   struct{ Result []sample }
	}
	if response.StatusCode != http.StatusOK {
		return nil, errors.New("query rejected")
	}
	if err := json.NewDecoder(io.LimitReader(response.Body, 16<<20)).Decode(&payload); err != nil {
		return nil, err
	}
	if payload.Status != "success" || payload.Data.Result == nil {
		return nil, errors.New("invalid query response")
	}
	return payload.Data.Result, nil
}

type service struct {
	Name string `json:"name"`
	Host string `json:"host"`
	Up   bool   `json:"isUp"`
}

type snapshot struct {
	Services  []service `json:"services"`
	Issue     string    `json:"serviceReadIssue,omitempty"`
	Hosts     []host    `json:"hosts"`
	Refreshed int64     `json:"lastRefreshedAt"`
}

func (provider client) snapshot(ctx context.Context, end int64) (snapshot, error) {
	samples, err := provider.fetch(ctx, "query", url.Values{"query": {metrics["services"]}})
	if err != nil {
		return snapshot{}, err
	}
	result := snapshot{Services: []service{}, Hosts: []host{}, Refreshed: end, Issue: "targetMissing"}
	for _, entry := range samples {
		result.addService(entry)
	}
	if len(result.Services) > 0 {
		result.Issue = ""
	}
	sort.Slice(result.Services, func(first, second int) bool {
		left, right := result.Services[first], result.Services[second]
		if left.Host != right.Host {
			return left.Host < right.Host
		}
		return left.Name < right.Name
	})
	return result, nil
}

func (result *snapshot) addService(entry sample) {
	current, ok := reading(entry.Value)
	if !ok {
		return
	}
	if entry.Metric["__name__"] == "up" {
		if current.Value == 1 {
			result.Issue = "noEndpointReadings"
		} else if result.Issue == "targetMissing" {
			result.Issue = "scrapeFailed"
		}
		return
	}
	name := entry.Metric["name"]
	if name == "" || current.Value != 0 && current.Value != 1 {
		return
	}
	group := entry.Metric["group"]
	if group == "" {
		group = "Unknown"
	}
	result.Services = append(result.Services, service{name, group, current.Value == 1})
}
