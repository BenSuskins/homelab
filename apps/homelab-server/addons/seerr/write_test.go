package seerr

import (
	"bytes"
	"errors"
	"log/slog"
	"net/http/httptest"
	"strings"
	"testing"
)

type failedResponse struct{ *httptest.ResponseRecorder }

func (failedResponse) Write([]byte) (int, error) {
	return 0, errors.New("private-token")
}

func TestResponseWriteFailureDoesNotLogErrorDetails(test *testing.T) {
	previous := slog.Default()
	defer slog.SetDefault(previous)
	var logs bytes.Buffer
	slog.SetDefault(slog.New(slog.NewTextHandler(&logs, nil)))
	send(failedResponse{httptest.NewRecorder()}, map[string]string{"result": "ok"})
	if !strings.Contains(logs.String(), "failed to write Seerr response") || strings.Contains(logs.String(), "private-token") {
		test.Fatalf("unexpected log: %s", logs.String())
	}
}
