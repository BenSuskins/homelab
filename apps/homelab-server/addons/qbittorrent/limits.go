package qbittorrent

import (
	"context"
	"math"
	"net/url"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
)

func (c *client) setting(ctx context.Context, name string) (int, error) {
	data, err := c.call(ctx, "transfer/"+name, nil)
	if err != nil {
		return 0, err
	}
	value, err := strconv.Atoi(strings.TrimSpace(string(data)))
	if err != nil || value < -1 {
		return 0, errUpstream
	}
	return value, nil
}

func (c *client) Speeds(ctx context.Context) (media.Speeds, error) {
	mode, err := c.setting(ctx, "speedLimitsMode")
	if err != nil {
		return media.Speeds{}, err
	}
	if mode != 0 && mode != 1 {
		return media.Speeds{}, errUpstream
	}
	download, err := c.setting(ctx, "downloadLimit")
	if err != nil {
		return media.Speeds{}, err
	}
	upload, err := c.setting(ctx, "uploadLimit")
	if err != nil {
		return media.Speeds{}, err
	}
	return media.Speeds{Alternative: mode == 1, Download: download, Upload: upload, Maximum: math.MaxInt32}, nil
}

func (c *client) UseAlternativeSpeeds(ctx context.Context, enabled bool) error {
	mode := "0"
	if enabled {
		mode = "1"
	}
	_, err := c.call(ctx, "transfer/setSpeedLimitsMode", url.Values{"mode": {mode}})
	return err
}

func (c *client) SetSpeed(ctx context.Context, direction media.Direction, bytes int) error {
	path := "transfer/setDownloadLimit"
	if direction == media.Outgoing {
		path = "transfer/setUploadLimit"
	}
	_, err := c.call(ctx, path, url.Values{"limit": {strconv.Itoa(bytes)}})
	return err
}
