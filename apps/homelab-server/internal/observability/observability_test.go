package observability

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
	"time"

	"github.com/coder/websocket"
)

func TestRequestMetricsAndLogsDoNotContainRequestData(t *testing.T) {
	var logs bytes.Buffer
	observer := New(slog.New(slog.NewJSONHandler(&logs, nil)))
	inner := http.NewServeMux()
	inner.HandleFunc("GET /v1/items/{id}", func(w http.ResponseWriter, request *http.Request) { w.WriteHeader(502) })
	outer := http.NewServeMux()
	outer.Handle("/v1/", inner)
	request := httptest.NewRequest("GET", "/v1/items/private-title?token=private-query", nil)
	request.Header.Set("Authorization", "Bearer private-token")
	response := httptest.NewRecorder()
	observer.Middleware(outer).ServeHTTP(response, request)
	metrics := httptest.NewRecorder()
	observer.Metrics().ServeHTTP(metrics, httptest.NewRequest("GET", "/metrics", nil))
	output := logs.String() + metrics.Body.String()
	for _, secret := range []string{"private-title", "private-query", "private-token"} {
		if strings.Contains(output, secret) {
			t.Fatalf("leaked request data: %s", secret)
		}
	}
	for _, expected := range []string{"homelab_http_requests_total", "GET /v1/items/{id}", "502", "http request"} {
		if !strings.Contains(output, expected) {
			t.Fatalf("missing %s in output %s", expected, output)
		}
	}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestUpstreamMetricsAndSafeErrors(t *testing.T) {
	var logs bytes.Buffer
	observer := New(slog.New(slog.NewJSONHandler(&logs, nil)))
	rt := observer.Transport("plex", roundTripFunc(func(r *http.Request) (*http.Response, error) {
		return nil, errors.New("secret-token at https://private-host")
	}))
	if _, err := rt.RoundTrip(httptest.NewRequest("GET", "https://private-host/path?token=secret-token", nil)); err == nil {
		t.Fatal("expected upstream failure")
	}
	metrics := httptest.NewRecorder()
	observer.Metrics().ServeHTTP(metrics, httptest.NewRequest("GET", "/metrics", nil))
	output := logs.String() + metrics.Body.String()
	if !strings.Contains(output, `homelab_upstream_requests_total{addon="plex",outcome="network"} 1`) {
		t.Fatal(output)
	}
	if strings.Contains(output, "secret-token") || strings.Contains(output, "private-host") {
		t.Fatal("upstream data leaked")
	}
}

func TestWebSocketStillUpgrades(t *testing.T) {
	observer := New(slog.New(slog.NewTextHandler(io.Discard, nil)))
	mux := http.NewServeMux()
	mux.HandleFunc("GET /stream", func(w http.ResponseWriter, request *http.Request) {
		conn, err := websocket.Accept(w, request, nil)
		if err != nil {
			return
		}
		defer func() {
			if err := conn.CloseNow(); err != nil {
				t.Error(err)
			}
		}()
		if err := conn.Write(request.Context(), websocket.MessageText, []byte("ok")); err != nil {
			t.Error(err)
		}
	})
	server := httptest.NewServer(observer.Middleware(mux))
	defer server.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	conn, _, err := websocket.Dial(ctx, "ws"+strings.TrimPrefix(server.URL, "http")+"/stream", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		if err := conn.CloseNow(); err != nil {
			t.Error(err)
		}
	}()
	_, message, err := conn.Read(ctx)
	if err != nil || string(message) != "ok" {
		t.Fatalf("websocket: %q %v", message, err)
	}
}
