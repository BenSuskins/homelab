package plex

import (
	"bytes"
	"context"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/BenSuskins/homelab/apps/homelab-server/internal/media"
	"github.com/BenSuskins/homelab/apps/homelab-server/sdk/addon"
)

type failingTransport struct{ stage string }

func (f failingTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	rec := httptest.NewRecorder()
	var body string
	switch {
	case strings.HasSuffix(request.URL.Path, "/identity"):
		if f.stage == "timeout" {
			return nil, context.DeadlineExceeded
		}
		rec.Header().Set("Content-Type", "application/xml")
		body = `<MediaContainer machineIdentifier="private-id"/>`
	case request.URL.Host == "clients.plex.tv":
		if f.stage == "unauthorized" {
			rec.WriteHeader(401)
			break
		}
		if f.stage == "not_shared" {
			body = `[]`
			break
		}
		body = `[{"clientIdentifier":"private-id","accessToken":"private-token"}]`
	default:
		body = `{broken private-title`
	}
	if _, err := io.WriteString(rec, body); err != nil {
		return nil, err
	}
	return rec.Result(), nil
}

func TestArrivalFailuresAreLoggedByStageWithoutCredentials(t *testing.T) {
	previous := slog.Default()
	defer slog.SetDefault(previous)
	for _, testCase := range []struct {
		stage, wantStage, category string
		reason                     error
	}{
		{"timeout", "identity", "timeout", media.ErrUnavailable},
		{"unauthorized", "authorize", "http_error", media.ErrNoAccess},
		{"not_shared", "authorize", "not_shared", media.ErrNoAccess},
		{"invalid", "arrivals", "decode", media.ErrUnavailable},
	} {
		t.Run(testCase.stage, func(t *testing.T) {
			var logs bytes.Buffer
			slog.SetDefault(slog.New(slog.NewJSONHandler(&logs, nil)))
			library := Library{addon.Connection{Origin: "http://private-host", Transport: failingTransport{testCase.stage}}}
			_, err := library.Arrivals(t.Context(), media.LibraryAccess{Token: "private-credential"})
			output := logs.String()
			if !errors.Is(err, testCase.reason) || !strings.Contains(output, `"stage":"`+testCase.wantStage+`"`) || !strings.Contains(output, `"category":"`+testCase.category+`"`) {
				t.Fatalf("error %v logs %s", err, output)
			}
			if strings.Contains(output, "private-") {
				t.Fatalf("sensitive data in log: %s", output)
			}
		})
	}
}
