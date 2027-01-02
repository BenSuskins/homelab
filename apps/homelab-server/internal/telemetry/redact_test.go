package telemetry

import (
	"bytes"
	"context"
	"errors"
	"log/slog"
	"net/url"
	"strings"
	"testing"
)

func TestScrubHidesPersonalDataAndKeepsWhatFailed(t *testing.T) {
	for _, test := range []struct{ name, text, want string }{
		{"url", `Get "https://calendar.example.com/private-abc/basic.ics?key=1": timeout`, `Get "https://calendar.example.com/[redacted]": timeout`},
		{"url with password", "https://ben:hunter2@example.com/x", "https://example.com/[redacted]"},
		{"bearer token", "rejected Bearer abc.def-123", "rejected [redacted]"},
		{"jwt", "bad eyJhbGciOi.eyJzdWIi.c2ln here", "bad [redacted] here"},
		{"assignment", "access_token=abc123 failed", "[redacted] failed"},
		{"json secret", `{"apiKey": "abc123"}`, `{"[redacted]"}`},
		{"email", "no user ben@example.co.uk", "no user [redacted]"},
		{"coordinates", "no route to 51.50735,-0.12776", "no route to [redacted]"},
		{"international phone", "sms to +44 7700 900123 failed", "sms to [redacted] failed"},
		{"uk phone", "sms to 07700900123 failed", "sms to [redacted] failed"},
		{"public address", "dial tcp 81.2.69.160:443: refused", "dial tcp [redacted]:443: refused"},
		{"public v6 address", "from 2001:4860:4860::8888", "from [redacted]"},
		{"home address", "dial tcp 192.168.0.202:8989: refused", "dial tcp 192.168.0.202:8989: refused"},
		{"ordinary text", "disk full at 12:30:45 after 3 tries", "disk full at 12:30:45 after 3 tries"},
	} {
		t.Run(test.name, func(t *testing.T) {
			if got := Scrub(test.text); got != test.want {
				t.Errorf("got %q, want %q", got, test.want)
			}
		})
	}
}

func TestLogsHidePersonalData(t *testing.T) {
	type person struct{ Nickname string }
	var output bytes.Buffer
	logger := slog.New(NewLogHandler(&output, slog.LevelInfo))
	logger.With("user_email", "leak-1").Info("call to https://example.com/leak-2",
		"error", &url.Error{Op: "Get", URL: "https://example.com/leak-3", Err: errors.New("refused")},
		"player_name", "leak-4",
		"struct", person{"leak-5"},
		"pointer", &person{"leak-6"},
		"map", map[string]string{"nickname": "leak-7"},
		"list", []string{"https://example.com/leak-8"},
		"latitude", 51.5,
		slog.Group("nested", "password", "leak-9", "attempts", 3),
		"location_configured", true,
	)
	line := output.String()
	if strings.Contains(line, "leak") || strings.Contains(line, "51.5") {
		t.Errorf("personal data in log: %s", line)
	}
	for _, kept := range []string{`"level":"INFO"`, "refused", `"attempts":3`, `"location_configured":true`} {
		if !strings.Contains(line, kept) {
			t.Errorf("missing %s in %s", kept, line)
		}
	}
}

func TestLogLevelIsRespected(t *testing.T) {
	var output bytes.Buffer
	logger := slog.New(NewLogHandler(&output, slog.LevelWarn))
	logger.InfoContext(context.Background(), "quiet")
	if output.Len() != 0 {
		t.Errorf("logged below the level: %s", output.String())
	}
}

func TestKeysAreMatchedByWord(t *testing.T) {
	for key, want := range map[string]bool{
		"user_email": true, "userEmail": true, "Authorization": true, "access_token": true, "home.address": true,
		"username": true, "route": false, "renamed": false, "usernames_hidden": false, "msg": false,
	} {
		if sensitive(key) != want {
			t.Errorf("sensitive(%q) = %t", key, !want)
		}
	}
}
