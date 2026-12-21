package seerr

import (
	"strconv"
	"strings"
)

type titleDetails struct {
	ID                        int
	MediaInfo                 *title
	Seasons                   []season
	ReleaseDate, FirstAirDate string
	Runtime                   int
	EpisodeRunTime            []int
}

func (details titleDetails) summary(kind string) string {
	name, date := "Movie", details.ReleaseDate
	if kind == "tv" {
		name, date = "TV series", details.FirstAirDate
	}
	fields := []string{name}
	if len(date) >= 4 {
		if year, err := strconv.Atoi(date[:4]); err == nil && year > 0 {
			fields = append(fields, date[:4])
		}
	}
	if kind == "movie" && details.Runtime > 0 {
		var parts []string
		if hours := details.Runtime / 60; hours > 0 {
			parts = append(parts, strconv.Itoa(hours)+" hr")
		}
		if minutes := details.Runtime % 60; minutes > 0 {
			parts = append(parts, strconv.Itoa(minutes)+" min")
		}
		fields = append(fields, strings.Join(parts, " "))
	} else if kind == "tv" {
		for _, minutes := range details.EpisodeRunTime {
			if minutes > 0 {
				fields = append(fields, strconv.Itoa(minutes)+" min per episode")
				break
			}
		}
	}
	return strings.Join(fields, " · ")
}

func summarize(items []mediaRequest) string {
	counts := map[string]int{}
	for _, item := range items {
		counts[item.Category]++
	}
	var parts []string
	for _, label := range []string{"pending", "downloading", "processing", "ready", "issue", "unknown"} {
		count := counts[label]
		if count == 0 {
			continue
		}
		if label == "issue" {
			label = "need attention"
			if count == 1 {
				label = "needs attention"
			}
		}
		parts = append(parts, strconv.Itoa(count)+" "+label)
	}
	return strings.Join(parts, " · ")
}
