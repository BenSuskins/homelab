package httpapi

import (
	"fmt"
	"math"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

// progressDetail reads like "50% · 12 min left". A download that isn't running says why first.
func progressDetail(item media.Download) string {
	var parts []string
	if item.State != media.Downloading {
		parts = append(parts, string(item.State))
	}
	if item.Progress < 1 {
		parts = append(parts, percent(item.Progress))
	}
	if item.Remaining > 0 {
		parts = append(parts, timeLeft(item.Remaining))
	}
	return strings.Join(parts, " · ")
}

// transferFacts reads like "1.5 GB · 3.2 MB/s · Queue #2".
func transferFacts(item media.Download) string {
	parts := []string{fileSize(item.Size)}
	if item.Speed != nil {
		parts = append(parts, fileSize(*item.Speed)+"/s")
	}
	if item.Position > 0 {
		parts = append(parts, "Queue #"+strconv.Itoa(item.Position))
	}
	return strings.Join(parts, " · ")
}

// percent rounds down, so 100% always means finished.
func percent(fraction float64) string { return strconv.Itoa(int(fraction*100)) + "%" }

// timeLeft reads like "1 hr 5 min left".
func timeLeft(remaining time.Duration) string {
	minutes := int(math.Ceil(remaining.Minutes()))
	hours, days := minutes/60, minutes/60/24
	switch {
	case days > 1:
		return strconv.Itoa(days) + " days left"
	case hours > 0 && minutes%60 > 0:
		return fmt.Sprintf("%d hr %d min left", hours, minutes%60)
	case hours > 0:
		return strconv.Itoa(hours) + " hr left"
	default:
		return strconv.Itoa(minutes) + " min left"
	}
}

// fileSize uses decimal units, as Apple's own apps do.
func fileSize(bytes int64) string {
	if bytes < 1000 {
		return strconv.FormatInt(bytes, 10) + " bytes"
	}
	value, unit := float64(bytes)/1000, 0
	units := []string{"KB", "MB", "GB", "TB", "PB"}
	for value >= 1000 && unit < len(units)-1 {
		value /= 1000
		unit++
	}
	if unit == 0 {
		return fmt.Sprintf("%.0f KB", value)
	}
	return strings.TrimSuffix(fmt.Sprintf("%.1f", value), ".0") + " " + units[unit]
}

// shortDate reads like "8 Jan", with the year when it isn't within half a year of now.
func shortDate(date, now time.Time) string {
	if distance := date.Sub(now).Abs(); distance < 183*24*time.Hour {
		return date.Format("2 Jan")
	}
	return date.Format("2 Jan 2006")
}

func speed(bytes int) string {
	switch {
	case bytes <= 0:
		return "Unlimited"
	case bytes%bytesPerKiB != 0:
		return strconv.Itoa(bytes) + " B/s"
	default:
		return strconv.Itoa(bytes/bytesPerKiB) + " KiB/s"
	}
}
