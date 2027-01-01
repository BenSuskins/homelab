// Package observability exposes bounded request and provider telemetry without
// recording credentials, URLs, query strings, request bodies or identities.
package observability

import (
	"context"
	"errors"
	"log/slog"
	"net"
	"net/http"
	"strconv"
	"time"

	"github.com/felixge/httpsnoop"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/collectors"
	"github.com/prometheus/client_golang/prometheus/promhttp"
)

type Observer struct {
	registry         *prometheus.Registry
	requests         *prometheus.CounterVec
	duration         *prometheus.HistogramVec
	upstream         *prometheus.CounterVec
	upstreamDuration *prometheus.HistogramVec
	logger           *slog.Logger
}

func New(logger *slog.Logger) *Observer {
	registry := prometheus.NewRegistry()
	observer := &Observer{
		registry: registry, logger: logger,
		requests:         prometheus.NewCounterVec(prometheus.CounterOpts{Name: "homelab_http_requests_total", Help: "Completed HTTP requests by registered route, method and status."}, []string{"route", "method", "status"}),
		duration:         prometheus.NewHistogramVec(prometheus.HistogramOpts{Name: "homelab_http_request_duration_seconds", Help: "HTTP request duration in seconds.", Buckets: prometheus.DefBuckets}, []string{"route", "method"}),
		upstream:         prometheus.NewCounterVec(prometheus.CounterOpts{Name: "homelab_upstream_requests_total", Help: "Provider requests by addon and outcome."}, []string{"addon", "outcome"}),
		upstreamDuration: prometheus.NewHistogramVec(prometheus.HistogramOpts{Name: "homelab_upstream_request_duration_seconds", Help: "Provider request duration in seconds.", Buckets: prometheus.DefBuckets}, []string{"addon"}),
	}
	registry.MustRegister(observer.requests, observer.duration, observer.upstream, observer.upstreamDuration, collectors.NewGoCollector(), collectors.NewProcessCollector(collectors.ProcessCollectorOpts{}))
	return observer
}

var Default = New(slog.Default())

func (observer *Observer) Metrics() http.Handler {
	return promhttp.HandlerFor(observer.registry, promhttp.HandlerOpts{})
}

// Middleware must run inside the router, which sets the pattern on the request it passes on.
// Route labels are registered patterns, never raw request paths.
func (observer *Observer) Middleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, request *http.Request) {
		metrics := httpsnoop.CaptureMetrics(next, w, request)
		method := safeMethod(request.Method)
		route := "unmatched"
		if request.Pattern != "" {
			route = method + " " + request.Pattern
		}
		status := strconv.Itoa(metrics.Code)
		observer.requests.WithLabelValues(route, method, status).Inc()
		observer.duration.WithLabelValues(route, method).Observe(metrics.Duration.Seconds())
		if route == "GET /v1/bootstrap" && metrics.Code < 400 {
			return
		}
		level := slog.LevelInfo
		if metrics.Code >= 500 {
			level = slog.LevelError
		} else if metrics.Code >= 400 {
			level = slog.LevelWarn
		}
		observer.logger.Log(request.Context(), level, "http request", "method", method, "route", route, "status", metrics.Code, "duration_ms", metrics.Duration.Milliseconds())
	})
}

func safeMethod(method string) string {
	switch method {
	case "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS":
		return method
	default:
		return "OTHER"
	}
}

type transport struct {
	next     http.RoundTripper
	addon    string
	observer *Observer
}

func (observer *Observer) Transport(addon string, next http.RoundTripper) http.RoundTripper {
	return transport{next: next, addon: addon, observer: observer}
}

func (t transport) RoundTrip(request *http.Request) (*http.Response, error) {
	start := time.Now()
	response, err := t.next.RoundTrip(request)
	outcome := "success"
	if err != nil {
		outcome = Category(err)
	} else if response.StatusCode >= 300 {
		outcome = "http_error"
	}
	t.observer.upstream.WithLabelValues(t.addon, outcome).Inc()
	t.observer.upstreamDuration.WithLabelValues(t.addon).Observe(time.Since(start).Seconds())
	if outcome != "success" && outcome != "cancelled" {
		attrs := []any{"addon", t.addon, "outcome", outcome, "duration_ms", time.Since(start).Milliseconds()}
		if response != nil {
			attrs = append(attrs, "status", response.StatusCode)
		}
		t.observer.logger.WarnContext(request.Context(), "upstream request failed", attrs...)
	}
	return response, err
}

func Category(err error) string {
	if errors.Is(err, context.Canceled) {
		return "cancelled"
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return "timeout"
	}
	var n net.Error
	if errors.As(err, &n) && n.Timeout() {
		return "timeout"
	}
	return "network"
}
