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
	o := &Observer{
		registry: registry, logger: logger,
		requests:         prometheus.NewCounterVec(prometheus.CounterOpts{Name: "homelab_http_requests_total", Help: "Completed HTTP requests by registered route, method and status."}, []string{"route", "method", "status"}),
		duration:         prometheus.NewHistogramVec(prometheus.HistogramOpts{Name: "homelab_http_request_duration_seconds", Help: "HTTP request duration in seconds.", Buckets: prometheus.DefBuckets}, []string{"route", "method"}),
		upstream:         prometheus.NewCounterVec(prometheus.CounterOpts{Name: "homelab_upstream_requests_total", Help: "Provider requests by addon and outcome."}, []string{"addon", "outcome"}),
		upstreamDuration: prometheus.NewHistogramVec(prometheus.HistogramOpts{Name: "homelab_upstream_request_duration_seconds", Help: "Provider request duration in seconds.", Buckets: prometheus.DefBuckets}, []string{"addon"}),
	}
	registry.MustRegister(o.requests, o.duration, o.upstream, o.upstreamDuration, collectors.NewGoCollector(), collectors.NewProcessCollector(collectors.ProcessCollectorOpts{}))
	return o
}

var Default = New(slog.Default())

func (o *Observer) Metrics() http.Handler {
	return promhttp.HandlerFor(o.registry, promhttp.HandlerOpts{})
}

// Route labels are registered ServeMux patterns, never raw request paths.
func (o *Observer) Middleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		m := httpsnoop.CaptureMetrics(next, w, r)
		route := r.Pattern
		if route == "" {
			route = "unmatched"
		}
		method := safeMethod(r.Method)
		status := strconv.Itoa(m.Code)
		o.requests.WithLabelValues(route, method, status).Inc()
		o.duration.WithLabelValues(route, method).Observe(m.Duration.Seconds())
		if route == "GET /v1/bootstrap" && m.Code < 400 {
			return
		}
		level := slog.LevelInfo
		if m.Code >= 500 {
			level = slog.LevelError
		} else if m.Code >= 400 {
			level = slog.LevelWarn
		}
		o.logger.Log(r.Context(), level, "http request", "method", method, "route", route, "status", m.Code, "duration_ms", m.Duration.Milliseconds())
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

func (o *Observer) Transport(addon string, next http.RoundTripper) http.RoundTripper {
	return transport{next: next, addon: addon, observer: o}
}
func (t transport) RoundTrip(r *http.Request) (*http.Response, error) {
	start := time.Now()
	response, err := t.next.RoundTrip(r)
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
		t.observer.logger.WarnContext(r.Context(), "upstream request failed", attrs...)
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
