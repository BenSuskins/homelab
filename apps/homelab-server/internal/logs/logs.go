// Package logs holds what a log line means: how loud it is, what it says and which lines a person asked for.
package logs

import (
	"context"
	"maps"
	"slices"
	"strings"
	"time"
)

// Limit is how many lines one read returns, newest first when there are more.
const Limit = 500

// Entry is a line as a container wrote it. Time is when the line was collected.
type Entry struct {
	Time   time.Time
	Labels map[string]string
	Raw    string
}

func (e Entry) Host() string      { return e.Labels["host"] }
func (e Entry) Container() string { return e.Labels["container"] }

// Query picks the containers to read. An empty name means all of them.
type Query struct {
	Host, Container string
	Window          time.Duration
}

// Snapshot is one read, oldest line first, with the names that a Query can use.
type Snapshot struct {
	Entries           []Entry
	Hosts, Containers []string
}

// Source is the port for a product that collects logs.
type Source interface {
	Name() string
	Read(ctx context.Context, query Query) (Snapshot, error)
	// Follow passes on new lines until ctx ends or a callback fails. It calls ready once it is
	// listening, and keeps the lines that arrive meanwhile.
	Follow(ctx context.Context, query Query, ready func() error, receive func([]Entry) error) error
}

// Line is an entry with its text taken apart.
type Line struct {
	Entry
	Record
}

// Written is the time that the container wrote, or the time the line was collected without one.
func (l Line) Written() time.Time {
	if l.Timestamp.IsZero() {
		return l.Time
	}
	return l.Timestamp
}

// Lines takes every entry apart.
func Lines(entries []Entry) []Line {
	lines := make([]Line, 0, len(entries))
	for _, entry := range entries {
		lines = append(lines, Line{entry, Parse(entry.Raw, entry.Time)})
	}
	return lines
}

// Filter narrows lines that were already read. The collector knows nothing about levels,
// because containers write them in their own way.
type Filter struct {
	// Level is empty for all of them.
	Level  Level
	Search string
}

func (f Filter) Active() bool { return f.Level != "" || strings.TrimSpace(f.Search) != "" }

// Apply returns the lines that match, and how many of each level match the search alone.
func (f Filter) Apply(lines []Line) ([]Line, map[Level]int) {
	term := strings.ToLower(strings.TrimSpace(f.Search))
	counts := map[Level]int{}
	matches := []Line{}
	for _, line := range lines {
		if !strings.Contains(strings.ToLower(line.Raw), term) &&
			!strings.Contains(strings.ToLower(line.Container()), term) {
			continue
		}
		counts[line.Level]++
		if f.Level == "" || line.Level == f.Level {
			matches = append(matches, line)
		}
	}
	return matches, counts
}

// Buffer holds the newest lines, up to Limit, while new ones arrive.
type Buffer struct{ Lines []Line }

// Add returns the lines that the buffer didn't have. A collector can send one again after it reconnects.
func (b *Buffer) Add(entries []Entry) []Line {
	added := []Line{}
	for _, line := range Lines(entries) {
		if !slices.ContainsFunc(b.Lines, line.same) {
			b.Lines = append(b.Lines, line)
			added = append(added, line)
		}
	}
	b.Lines = slices.Clone(b.Lines[max(0, len(b.Lines)-Limit):])
	return added
}

func (l Line) same(other Line) bool {
	return l.Time.Equal(other.Time) && l.Raw == other.Raw && maps.Equal(l.Labels, other.Labels)
}
