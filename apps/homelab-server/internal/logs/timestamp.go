package logs

import (
	"strconv"
	"strings"
	"time"
)

// zoneless formats don't say which time zone they are in. AdGuard and Sonarr write them.
var zoneless = []string{"2006/01/02 15:04:05", "2006-01-02 15:04:05"}

// zoneStep is the smallest difference between two time zones that matters here.
const zoneStep = 30 * time.Minute

// parseTime is zero when the value isn't a time.
func parseTime(value string, collected time.Time) time.Time {
	value = strings.Trim(value, `"[] `)
	if found, err := time.Parse(time.RFC3339, value); err == nil {
		return found
	}
	for _, format := range zoneless {
		if found, err := time.Parse(format, value); err == nil {
			// Lines are collected within seconds, so the rest of the difference is the time zone.
			return found.Add(collected.Sub(found).Round(zoneStep))
		}
	}
	return unixTime(value)
}

// unixTime reads seconds or milliseconds. The bounds keep a status code or a size from reading as a time.
func unixTime(value string) time.Time {
	const earliest, latest = 1e9, 4e9
	seconds, err := strconv.ParseFloat(value, 64)
	if err != nil {
		return time.Time{}
	}
	if seconds >= earliest*1000 && seconds <= latest*1000 {
		seconds /= 1000
	}
	if seconds < earliest || seconds > latest {
		return time.Time{}
	}
	return time.UnixMilli(int64(seconds * 1000))
}
