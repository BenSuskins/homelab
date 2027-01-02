package telemetry

import (
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/pprof"
	"runtime/debug"
	"slices"

	"github.com/felixge/httpsnoop"
	"github.com/go-chi/chi/v5"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	"go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"
	"go.opentelemetry.io/otel/codes"
	"go.opentelemetry.io/otel/propagation"
	"go.opentelemetry.io/otel/trace"
)

// TraceHeader carries the trace ID back to the client, so a reported problem can be found.
const TraceHeader = "X-Trace-Id"

// isolated neither trusts trace IDs from callers nor sends ours to other companies.
var isolated = propagation.NewCompositeTextMapPropagator()

// Middleware gives each request a span, a duration and a log line, and turns a panic into a 500.
// It reads the route from chi, so add it with router.Use, before any other middleware.
// Probe paths are health checks. They are only logged when they fail.
func Middleware(probes ...string) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return otelhttp.NewHandler(
			observe(next, probes),
			"request",
			otelhttp.WithPropagators(isolated),
			otelhttp.WithFilter(func(request *http.Request) bool { return !slices.Contains(probes, request.URL.Path) }),
		)
	}
}

func observe(next http.Handler, probes []string) http.Handler {
	return http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		ctx, waited := withTotals(request.Context())
		request = request.WithContext(ctx)
		span := trace.SpanFromContext(ctx)
		if span.SpanContext().IsValid() {
			writer.Header().Set(TraceHeader, span.SpanContext().TraceID().String())
		}
		captured := httpsnoop.CaptureMetricsFn(writer, func(writer http.ResponseWriter) {
			defer recoverPanic(writer, request)
			next.ServeHTTP(writer, request)
		})
		method, route := knownMethod(request.Method), RoutePattern(request)
		if labels, found := otelhttp.LabelerFromContext(ctx); found {
			labels.Add(keyRoute.String(route))
		}
		span.SetName(method + " " + route)
		span.SetAttributes(keyRoute.String(route))

		if captured.Code < http.StatusBadRequest && slices.Contains(probes, request.URL.Path) {
			return
		}
		slog.LogAttrs(ctx, levelFor(captured.Code), "http request", append([]slog.Attr{
			slog.String("method", method),
			slog.String("route", route),
			slog.Int("status", captured.Code),
			slog.Int64("duration_ms", captured.Duration.Milliseconds()),
			slog.Int64("bytes", captured.Written),
		}, waited.attributes()...)...)
	})
}

func recoverPanic(writer http.ResponseWriter, request *http.Request) {
	reason := recover()
	if reason == nil {
		return
	}
	if err, ok := reason.(error); ok && errors.Is(err, http.ErrAbortHandler) {
		panic(reason)
	}
	message := Scrub(fmt.Sprint(reason))
	trace.SpanFromContext(request.Context()).SetStatus(codes.Error, message)
	slog.ErrorContext(request.Context(), "request panicked", "reason", message, "stack", string(debug.Stack()))
	writer.WriteHeader(http.StatusInternalServerError)
}

// RoutePattern returns the matched route, never the path, which can hold identifiers.
func RoutePattern(request *http.Request) string {
	if route := chi.RouteContext(request.Context()); route != nil && route.RoutePattern() != "" {
		return route.RoutePattern()
	}
	return "unmatched"
}

func levelFor(status int) slog.Level {
	switch {
	case status >= http.StatusInternalServerError:
		return slog.LevelError
	case status >= http.StatusBadRequest:
		return slog.LevelWarn
	default:
		return slog.LevelInfo
	}
}

func knownMethod(method string) string {
	switch method {
	case http.MethodGet, http.MethodHead, http.MethodPost, http.MethodPut,
		http.MethodPatch, http.MethodDelete, http.MethodOptions:
		return method
	default:
		return "OTHER"
	}
}

func (t *Telemetry) operations() http.Handler {
	router := chi.NewRouter()
	// OpenMetrics is the format that can link a slow request to its trace.
	router.Handle("/metrics", promhttp.HandlerFor(t.registry, promhttp.HandlerOpts{EnableOpenMetrics: true}))
	router.HandleFunc("/debug/pprof/", pprof.Index)
	router.HandleFunc("/debug/pprof/{profile}", pprof.Index)
	router.HandleFunc("/debug/pprof/profile", pprof.Profile)
	router.HandleFunc("/debug/pprof/symbol", pprof.Symbol)
	router.HandleFunc("/debug/pprof/trace", pprof.Trace)
	return router
}
