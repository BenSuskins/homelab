package qbittorrent

import (
	"context"
	"encoding/json"
	"net/url"
	"slices"
	"strings"
	"time"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

// unknownETA is what qBittorrent reports when it can't estimate the time left.
const unknownETA = 8640000

type torrent struct {
	Hash, Name, State string
	Progress          float64
	DLSpeed, Size     int64
	ETA, Priority     int
}

func (t torrent) stopped() bool {
	return strings.HasPrefix(t.State, "paused") || strings.HasPrefix(t.State, "stopped")
}

func (t torrent) download() media.Download {
	item := media.Download{
		ID: t.Hash, Name: t.Name, State: t.state(), Stopped: t.stopped(),
		Progress: t.Progress, Size: t.Size, Position: max(t.Priority, 0),
	}
	if !item.Stopped && t.Progress < 1 {
		item.Speed = &t.DLSpeed
		if t.ETA > 0 && t.ETA < unknownETA {
			item.Remaining = time.Duration(t.ETA) * time.Second
		}
	}
	return item
}

func (t torrent) state() media.State {
	switch t.State {
	case "error":
		return media.Failed
	case "missingFiles":
		return media.MissingFiles
	case "stalledDL":
		return media.Stalled
	case "queuedDL", "queuedUP":
		return media.Queued
	case "checkingDL", "checkingUP", "checkingResumeData":
		return media.Checking
	case "metaDL", "forcedMetaDL":
		return media.GettingMetadata
	case "moving":
		return media.Moving
	}
	switch {
	case t.stopped():
		return media.Paused
	case t.Progress >= 1:
		return media.Downloaded
	default:
		return media.Downloading
	}
}

func (c *client) List(ctx context.Context) ([]media.Download, error) {
	data, err := c.call(ctx, "torrents/info", nil)
	if err != nil {
		return nil, err
	}
	var torrents []torrent
	if json.Unmarshal(data, &torrents) != nil || torrents == nil {
		return nil, errUpstream
	}
	items := make([]media.Download, 0, len(torrents))
	for _, entry := range torrents {
		items = append(items, entry.download())
	}
	return items, nil
}

func (c *client) retry(ctx context.Context, hash string) error {
	items, err := c.List(ctx)
	if err != nil {
		return err
	}
	index := slices.IndexFunc(items, func(item media.Download) bool { return item.ID == hash })
	if index < 0 || items[index].RetryLabel() == "" {
		return media.ErrInvalid
	}
	operation := "recheck"
	if items[index].State == media.Stalled {
		operation = "reannounce"
	}
	_, err = c.call(ctx, "torrents/"+operation, url.Values{"hashes": {hash}})
	return err
}
