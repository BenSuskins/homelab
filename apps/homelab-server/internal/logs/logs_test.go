package logs

import (
	"reflect"
	"strings"
	"testing"
	"time"
)

var collected = time.Date(2026, 9, 17, 9, 41, 3, 0, time.UTC)

func TestLinesAreTakenApart(test *testing.T) {
	stamp := time.Date(2026, 9, 17, 9, 41, 2, 118e6, time.UTC)
	for line, want := range map[string]Record{
		`ts=2026-09-17T09:41:02.118Z level=warn msg="retrying" component=loki attempt=3`: {
			Logfmt, Warning, true, stamp, "retrying", []Field{{"component", "loki"}, {"attempt", "3"}},
		},
		`level=error msg="cannot open \"/data/db\"\nstop" bare caller=store.go:88 empty=`: {
			Logfmt, Error, true, time.Time{}, "cannot open \"/data/db\"\nstop", []Field{{"caller", "store.go:88"}, {"empty", ""}},
		},
		`{"Level":"error","msg":"backend down","time":"2026-09-17T09:41:02.118Z","status":502,"retry":true,"a":[1.50,null,{"b":"c"}]}`: {
			JSON, Error, true, stamp, "backend down", []Field{{"a", "[1.50, null, {b: c}]"}, {"retry", "true"}, {"status", "502"}},
		},
		`{"status":502,"path":"/error"}`: {
			JSON, Error, false, time.Time{}, `{"status":502,"path":"/error"}`, []Field{{"path", "/error"}, {"status", "502"}},
		},
		"2026/09/17 09:41:02.118 [error] AdGuard could not bind :53": {
			Plain, Error, true, stamp, "AdGuard could not bind :53", nil,
		},
		// Written in British summer time.
		"2026-09-17 10:41:02.118 INFO: Ready": {Plain, Info, true, stamp, "Ready", nil},
		"Plex Media Server starting up":       {Plain, Info, false, time.Time{}, "Plex Media Server starting up", nil},
		"{not json after all":                 {Plain, Info, false, time.Time{}, "{not json after all", nil},
		"|====> 87% <====|":                   {Plain, Info, false, time.Time{}, "|====> 87% <====|", nil},
		"Started sync with mode=fast and target=nas": {
			Plain, Info, false, time.Time{}, "Started sync with mode=fast and target=nas", nil,
		},
		"[warn]": {Plain, Warning, true, time.Time{}, "[warn]", nil},
		"":       {Plain, Info, false, time.Time{}, "", nil},
	} {
		got := Parse(line, collected)
		if !got.Timestamp.Equal(want.Timestamp) {
			test.Errorf("%s was written at %v", line, got.Timestamp)
		}
		got.Timestamp, want.Timestamp = time.Time{}, time.Time{}
		if !reflect.DeepEqual(got, want) {
			test.Errorf("%s\n got %#v\nwant %#v", line, got, want)
		}
	}
}

func TestLevelWords(test *testing.T) {
	for word, want := range map[string]Level{
		"FATAL": Error, "eror": Error, "WRN": Warning, "notice": Info, "trace": Debug, "starting": "",
	} {
		if got := declaredLevel(word); got != want {
			test.Errorf("%s is %q", word, got)
		}
	}
}

func TestGuessedLevels(test *testing.T) {
	for line, want := range map[string]Level{
		"ERROR failed to connect": Error, "panic: runtime error": Error, "WARN disk nearly full": Warning,
		"GET /api/v1/status 200": Info, strings.Repeat("é", guessLength) + " error": Info,
	} {
		if got := guessLevel(line); got != want {
			test.Errorf("%s is %q", line, got)
		}
	}
}

func TestUnixTimesAreBounded(test *testing.T) {
	for value, want := range map[string]int64{"1790000000": 1790000000, "1790000000500": 1790000000, "502": 0, "99999999999": 0} {
		got := parseTime(value, collected)
		if want == 0 && !got.IsZero() || want != 0 && got.Unix() != want {
			test.Errorf("%s is %v", value, got)
		}
	}
}

func TestFilterCountsLevelsBeforeNarrowingToOne(test *testing.T) {
	label := map[string]string{"container": "Plex"}
	lines := Lines([]Entry{{Raw: "level=error msg=Disk"}, {Raw: "[info] disk ready"}, {Raw: "[info] x", Labels: label}})
	matches, counts := Filter{Level: Info, Search: " DISK "}.Apply(lines)
	if len(matches) != 1 || matches[0].Message != "disk ready" || counts[Error] != 1 || counts[Info] != 1 {
		test.Errorf("%v %v", matches, counts)
	}
	if matches, _ := (Filter{Search: "plex"}).Apply(lines); len(matches) != 1 {
		test.Error(matches)
	}
	if matches, _ := (Filter{}).Apply(lines); len(matches) != 3 {
		test.Error(matches)
	}
}

func TestBufferKeepsTheNewestLinesOnce(test *testing.T) {
	var buffer Buffer
	entries := make([]Entry, Limit)
	for index := range entries {
		entries[index] = Entry{Time: collected.Add(time.Duration(index)), Raw: "line"}
	}
	buffer.Add(entries)
	added := buffer.Add([]Entry{entries[Limit-1], {Time: collected, Raw: "new"}})
	if len(added) != 1 || added[0].Raw != "new" || len(buffer.Lines) != Limit || buffer.Lines[Limit-1].Raw != "new" {
		test.Errorf("%d added, %d kept", len(added), len(buffer.Lines))
	}
}
