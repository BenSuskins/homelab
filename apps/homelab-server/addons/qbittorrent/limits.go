package qbittorrent

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/url"
	"strconv"
	"strings"
)

func (provider client) setting(ctx context.Context, name string) (int, error) {
	data, err := provider.call(ctx, "transfer/"+name, nil)
	if err != nil {
		return 0, err
	}
	value, err := strconv.Atoi(strings.TrimSpace(string(data)))
	if err != nil || value < -1 {
		return 0, errUpstream
	}
	return value, nil
}

func (provider client) alternative(ctx context.Context) (bool, error) {
	mode, err := provider.setting(ctx, "speedLimitsMode")
	if err != nil || mode < 0 || mode > 1 {
		return false, errUpstream
	}
	return mode == 1, nil
}

func (provider client) limits(response http.ResponseWriter, request *http.Request) {
	ctx := request.Context()
	turtle, err := provider.alternative(ctx)
	if err != nil {
		response.WriteHeader(http.StatusBadGateway)
		return
	}
	download, err := provider.setting(ctx, "downloadLimit")
	if err != nil {
		response.WriteHeader(http.StatusBadGateway)
		return
	}
	upload, err := provider.setting(ctx, "uploadLimit")
	if err != nil {
		response.WriteHeader(http.StatusBadGateway)
		return
	}
	response.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(response).
		Encode(map[string]any{"turtle": turtle, "download": download, "upload": upload, "maximumKiB": maximumKiB}); err != nil {
		slog.Error("Failed to write JSON response")
	}
}

const maximumKiB = 2147483647 / 1024

func (provider client) setLimit(ctx context.Context, input command) error {
	if input.Action == "setMode" {
		if input.Direction != "" || input.KiB != nil {
			return errInput
		}
		mode := "0"
		if *input.Turtle {
			mode = "1"
		}
		_, err := provider.call(ctx, "transfer/setSpeedLimitsMode", url.Values{"mode": {mode}})
		return err
	}
	if input.Direction != "upload" && input.Direction != "download" {
		return errInput
	}
	if input.KiB == nil || *input.KiB < 0 || *input.KiB > maximumKiB {
		return errInput
	}
	active, err := provider.alternative(ctx)
	if err != nil {
		return err
	}
	if active != *input.Turtle {
		return errModeChanged
	}
	path := "transfer/setDownloadLimit"
	if input.Direction == "upload" {
		path = "transfer/setUploadLimit"
	}
	_, err = provider.call(ctx, path, url.Values{"limit": {strconv.Itoa(*input.KiB * 1024)}})
	return err
}
