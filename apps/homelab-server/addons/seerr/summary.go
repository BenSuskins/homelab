package seerr

import (
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

type titleDetails struct {
	ID                        int
	MediaInfo                 *title
	Seasons                   []season
	ReleaseDate, FirstAirDate string
	Runtime                   int
	EpisodeRunTime            []int
}

func (details titleDetails) summary(kind media.Kind) string {
	name, date := "Movie", details.ReleaseDate
	if kind == media.Series {
		name, date = "TV series", details.FirstAirDate
	}
	fields := []string{name}
	if len(date) >= 4 {
		if year, err := strconv.Atoi(date[:4]); err == nil && year > 0 {
			fields = append(fields, date[:4])
		}
	}
	if kind == media.Movie && details.Runtime > 0 {
		fields = append(fields, movieRuntime(details.Runtime))
	} else if kind == media.Series {
		for _, minutes := range details.EpisodeRunTime {
			if minutes > 0 {
				fields = append(fields, strconv.Itoa(minutes)+" min per episode")
				break
			}
		}
	}
	return strings.Join(fields, " · ")
}

func movieRuntime(runtime int) string {
	var parts []string
	if hours := runtime / 60; hours > 0 {
		parts = append(parts, strconv.Itoa(hours)+" hr")
	}
	if minutes := runtime % 60; minutes > 0 {
		parts = append(parts, strconv.Itoa(minutes)+" min")
	}
	return strings.Join(parts, " ")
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
