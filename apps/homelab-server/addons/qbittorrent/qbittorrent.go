package qbittorrent

import (
	"context"
	"encoding/hex"
	"errors"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/upstream"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

func Definition() addon.Definition {
	return addon.Definition{
		ID: "qbittorrent",
		Views: []addon.View{
			{Name: "downloads", Tab: "media"},
		},
		SecretEnv: "QBITTORRENT_API_KEY",
		Configure: addon.Service(operations),
	}
}

func operations(connection addon.Connection) []addon.Operation {
	var routes []addon.Operation
	for _, path := range []string{
		"torrents/info", "transfer/speedLimitsMode", "transfer/downloadLimit", "transfer/uploadLimit",
		"transfer/setSpeedLimitsMode", "transfer/setDownloadLimit", "transfer/setUploadLimit",
		"torrents/pause", "torrents/resume", "torrents/recheck", "torrents/reannounce", "torrents/delete",
	} {
		method := "POST"
		switch path {
		case "torrents/info", "transfer/speedLimitsMode", "transfer/downloadLimit", "transfer/uploadLimit":
			method = "GET"
		}
		routes = append(
			routes,
			addon.Operation{
				Pattern:  method + " /v1/addons/qbittorrent/api/v2/" + path,
				Audience: addon.Members,
				Handle:   endpoint(connection, path),
			},
		)
	}
	return routes
}

func endpoint(connection addon.Connection, operation string) http.HandlerFunc {
	return func(response http.ResponseWriter, request *http.Request) {
		headers := make(http.Header)
		headers.Set("X-API-Key", connection.Secret)
		headers.Set("Origin", connection.Origin)
		headers.Set("Content-Type", "application/x-www-form-urlencoded")
		outbound := upstream.Request{Origin: connection.Origin, Headers: headers, Path: "/api/v2/" + operation}
		if request.Method == "POST" {
			request.Header.Set("Content-Type", "application/x-www-form-urlencoded")
			if request.ParseForm() != nil || !validForm(operation, request.PostForm) {
				response.WriteHeader(400)
				return
			}
			outbound.Body = request.PostForm.Encode()
		}
		if operation == "torrents/pause" || operation == "torrents/resume" {
			major, err := version(request.Context(), connection, headers)
			if err != nil {
				response.WriteHeader(502)
				return
			}
			if major >= 5 {
				outbound.Path = map[string]string{"torrents/pause": "/api/v2/torrents/stop", "torrents/resume": "/api/v2/torrents/start"}[operation]
			}
		}
		outbound.Send(response, request, connection.Transport)
	}
}

func validForm(operation string, form url.Values) bool {
	for _, values := range form {
		if len(values) != 1 {
			return false
		}
	}
	switch operation {
	case "transfer/setSpeedLimitsMode":
		return len(form) == 1 && (form.Get("mode") == "0" || form.Get("mode") == "1")
	case "transfer/setDownloadLimit", "transfer/setUploadLimit":
		_, err := strconv.ParseUint(form.Get("limit"), 10, 31)
		return len(form) == 1 && err == nil
	}
	hash := form.Get("hashes")
	if hash == "all" {
		return len(form) == 1 && (operation == "torrents/pause" || operation == "torrents/resume")
	}
	if _, err := hex.DecodeString(hash); err != nil || len(hash) != 40 && len(hash) != 64 {
		return false
	}
	if operation == "torrents/delete" {
		return len(form) == 2 && (form.Get("deleteFiles") == "true" || form.Get("deleteFiles") == "false")
	}
	return len(form) == 1
}

func version(ctx context.Context, connection addon.Connection, headers http.Header) (int, error) {
	request, err := http.NewRequestWithContext(ctx, "GET", connection.Origin+"/api/v2/app/version", nil)
	if err != nil {
		return 0, err
	}
	request.Header = headers.Clone()
	response, err := connection.Transport.RoundTrip(request)
	if err != nil {
		return 0, err
	}
	defer response.Body.Close()
	if response.StatusCode != 200 {
		return 0, errors.New("version unavailable")
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, 64))
	if err != nil {
		return 0, err
	}
	major, _, _ := strings.Cut(strings.TrimPrefix(strings.TrimSpace(string(data)), "v"), ".")
	return strconv.Atoi(major)
}
