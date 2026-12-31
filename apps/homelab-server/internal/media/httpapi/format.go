package httpapi

import (
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

// detail reads like "50% · Downloading · 1.5 GB · Queue #2 · 3.2 MB/s · ETA 0:12:05".
func detail(item media.Download) string {
	// Rounded down, so 100% always means finished.
	parts := []string{strconv.Itoa(int(item.Progress*100)) + "%", string(item.State), fileSize(item.Size)}
	if item.Position > 0 {
		parts = append(parts, "Queue #"+strconv.Itoa(item.Position))
	}
	if item.Speed != nil {
		parts = append(parts, fileSize(*item.Speed)+"/s")
	}
	if item.Remaining > 0 {
		parts = append(parts, "ETA "+clock(item.Remaining))
	}
	return strings.Join(parts, " · ")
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

func clock(remaining time.Duration) string {
	seconds := int(remaining.Seconds())
	return fmt.Sprintf("%d:%02d:%02d", seconds/3600, seconds/60%60, seconds%60)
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
