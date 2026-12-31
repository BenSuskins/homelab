package httpapi

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"maps"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/logs"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/screen"
)

const (
	windowParameter    = "window"
	hostParameter      = "host"
	containerParameter = "container"
	levelParameter     = "level"
	searchParameter    = "search"
)

type page struct {
	// Detail describes the stream.
	Detail  string          `json:"detail"`
	Search  string          `json:"search"`
	Filters []screen.Filter `json:"filters"`
	Range   screen.Filter   `json:"range"`
	Heading string          `json:"heading"`
	List    list            `json:"list"`
}

// list is the newest lines first. In a live update, Rows holds only the new ones.
type list struct {
	Summary string        `json:"summary"`
	Levels  []levelChoice `json:"levels"`
	Rows    []row         `json:"rows"`
	// Count is how many rows to keep, with the new ones on top.
	Count int           `json:"count"`
	Empty *screen.Empty `json:"empty,omitempty"`
	// Clear is the button that drops every filter. It is empty when there is none to drop.
	Clear string `json:"clear,omitempty"`
}

type levelChoice struct {
	Value    string `json:"value"`
	Label    string `json:"label"`
	Tone     string `json:"tone"`
	Count    int    `json:"count"`
	Selected bool   `json:"selected"`
	Disabled bool   `json:"disabled"`
}

type row struct {
	ID      string        `json:"id"`
	Level   screen.Status `json:"level"`
	Source  string        `json:"source"`
	Message string        `json:"message"`
	// Code suits a line that has no structure of its own.
	Code bool `json:"code"`
	// Written is in Unix seconds, to the millisecond.
	Written float64 `json:"written"`
	Detail  detail  `json:"detail"`
}

type detail struct {
	// Note says whether the line named its level.
	Note     string    `json:"note"`
	Shape    string    `json:"shape"`
	Title    string    `json:"title,omitempty"`
	Isolate  *isolate  `json:"isolate,omitempty"`
	Readings []reading `json:"readings"`
	Tables   []table   `json:"tables"`
	Raw      string    `json:"raw"`
}

// isolate narrows the list to where the line came from.
type isolate struct {
	Label string `json:"label"`
	Name  string `json:"name"`
	Value string `json:"value"`
}

// reading has either a value or a time in Unix seconds.
type reading struct {
	Label string  `json:"label"`
	Value string  `json:"value,omitempty"`
	Time  float64 `json:"time,omitempty"`
}

type table struct {
	Heading string `json:"heading"`
	Count   string `json:"count,omitempty"`
	Rows    []pair `json:"rows"`
}

type pair struct {
	Key   string `json:"key"`
	Value string `json:"value"`
}

func present(snapshot logs.Snapshot, chosen selection) page {
	lines := logs.Lines(snapshot.Entries)
	return page{
		Detail: count(len(snapshot.Containers), "container") + " · latest activity first",
		Search: "Search message or container",
		Filters: []screen.Filter{
			choices(hostParameter, "Host", "All hosts", chosen.host, snapshot.Hosts),
			choices(containerParameter, "Container", "All containers", chosen.container, snapshot.Containers),
		},
		Range:   presentRange(chosen.window),
		Heading: "Recent entries",
		List:    presentList(lines, lines, chosen),
	}
}

// choices always offers the selected name, even when it logged nothing in this window.
func choices(name, label, all, selected string, values []string) screen.Filter {
	if selected != "" && !slices.Contains(values, selected) {
		values = append([]string{selected}, values...)
	}
	filter := screen.Filter{Name: name, Label: label, Selected: selected, Menu: true}
	filter.Options = append(filter.Options, screen.Option{Label: all})
	for _, value := range values {
		filter.Options = append(filter.Options, screen.Option{Value: value, Label: value})
	}
	return filter
}

func presentRange(selected string) screen.Filter {
	filter := screen.Filter{Name: windowParameter, Label: "Range", Selected: selected}
	for _, offered := range windows {
		filter.Options = append(
			filter.Options, screen.Option{Value: offered.value, Label: offered.short, Spoken: offered.spoken},
		)
	}
	return filter
}

// presentList describes every line that was read, and holds rows for the added ones.
func presentList(lines, added []logs.Line, chosen selection) list {
	matches, counts := chosen.filter.Apply(lines)
	fresh, _ := chosen.filter.Apply(added)
	result := list{
		Summary: count(len(lines), "line"), Levels: presentLevels(counts, chosen.filter.Level),
		Rows: make([]row, 0, len(fresh)), Count: len(matches),
	}
	if len(matches) != len(lines) {
		result.Summary = strconv.Itoa(len(matches)) + " of " + result.Summary
	}
	slices.Reverse(fresh)
	for _, line := range fresh {
		result.Rows = append(result.Rows, presentRow(line))
	}
	if len(matches) > 0 {
		return result
	}
	if chosen.active() {
		result.Clear = "Clear filters"
	}
	result.Empty = &screen.Empty{
		Title: "No logs in this window", Message: "Nothing matched the selected host, container and range.",
		Symbol: "doc.text.magnifyingglass",
	}
	if len(lines) > 0 {
		result.Empty.Title = "Nothing matches these filters"
		result.Empty.Message = count(len(lines), "line") + " read. None match the level or the search."
	}
	return result
}

func presentLevels(counts map[logs.Level]int, selected logs.Level) []levelChoice {
	total := 0
	for _, found := range counts {
		total += found
	}
	levels := []levelChoice{{Label: "All", Tone: "secondary", Count: total, Selected: selected == ""}}
	for _, level := range logs.Levels {
		status, found := levelStatus(level), counts[level]
		levels = append(levels, levelChoice{
			Value: string(level), Label: status.Label, Tone: status.Tone, Count: found,
			Selected: level == selected, Disabled: found == 0 && level != selected,
		})
	}
	return levels
}

// levelStatus gives colour to the loud levels only, because almost every line is one of the others.
func levelStatus(level logs.Level) screen.Status {
	switch level {
	case logs.Error:
		return screen.Status{Label: "ERR", Tone: "negative"}
	case logs.Warning:
		return screen.Status{Label: "WARN", Tone: "warning"}
	case logs.Debug:
		return screen.Status{Label: "DBG", Tone: "secondary"}
	case logs.Info:
	}
	return screen.Status{Label: "INFO", Tone: "secondary"}
}

func presentRow(line logs.Line) row {
	source := slices.DeleteFunc([]string{line.Host(), line.Container()}, func(name string) bool { return name == "" })
	return row{
		ID: identity(line), Level: levelStatus(line.Level), Source: strings.Join(source, " · "),
		Message: line.Message, Code: line.Shape == logs.Plain, Written: seconds(line.Written()),
		Detail: presentDetail(line),
	}
}

func presentDetail(line logs.Line) detail {
	result := detail{
		Note: "inferred", Shape: string(line.Shape), Title: line.Container(), Raw: line.Raw,
		Readings: []reading{}, Tables: []table{},
	}
	if line.Declared {
		result.Note = "declared"
	}
	if name := line.Container(); name != "" {
		result.Isolate = &isolate{Label: "Only " + name, Name: containerParameter, Value: name}
	}
	if name := line.Host(); name != "" {
		result.Readings = append(result.Readings, reading{Label: "Host", Value: name})
	}
	result.Readings = append(result.Readings, reading{Label: "Written", Time: seconds(line.Written())})
	if !line.Timestamp.IsZero() {
		result.Readings = append(result.Readings, reading{Label: "Ingested", Time: seconds(line.Time)})
	}
	if len(line.Fields) > 0 {
		fields := table{Heading: "Fields", Count: strconv.Itoa(len(line.Fields))}
		for _, field := range line.Fields {
			fields.Rows = append(fields.Rows, pair(field))
		}
		result.Tables = append(result.Tables, fields)
	}
	if len(line.Labels) > 0 {
		labels := table{Heading: "Stream labels"}
		for _, key := range slices.Sorted(maps.Keys(line.Labels)) {
			labels.Rows = append(labels.Rows, pair{key, line.Labels[key]})
		}
		result.Tables = append(result.Tables, labels)
	}
	return result
}

// identity is the same whenever the same line is read again.
func identity(line logs.Line) string {
	// Maps print in key order.
	sum := sha256.Sum256(fmt.Appendf(nil, "%d %q %s", line.Time.UnixNano(), line.Labels, line.Raw))
	return hex.EncodeToString(sum[:16])
}

func seconds(moment time.Time) float64 {
	return float64(moment.UnixMilli()) / float64(time.Second/time.Millisecond)
}

func count(number int, noun string) string {
	if number != 1 {
		noun += "s"
	}
	return strconv.Itoa(number) + " " + noun
}
