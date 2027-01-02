// Package telemetry gives every Go service the same logs, metrics, traces and profiles.
//
// Canonical copy: BenSuskins/repo-templates, templates/telemetry. Edit it there, then run
// scripts/copy-telemetry.sh. It imports nothing from the service that holds it.
//
// Start sets the process-wide slog logger and OpenTelemetry providers. Everything else here
// uses those, so tests that never call Start record nothing.
package telemetry

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"runtime"
	"strings"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/collectors"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	prometheusexporter "go.opentelemetry.io/otel/exporters/prometheus"
	sdkmetric "go.opentelemetry.io/otel/sdk/metric"
	"go.opentelemetry.io/otel/sdk/resource"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"golang.org/x/time/rate"
)

const (
	scope = "telemetry"
	// One in this many contended locks is recorded in the mutex profile.
	mutexProfileFraction = 100
)

// Telemetry owns the exporters and the private operations server.
type Telemetry struct {
	registry *prometheus.Registry
	traces   *sdktrace.TracerProvider
	metrics  *sdkmetric.MeterProvider
	server   *http.Server
}

// Start sets up telemetry for the named service and serves metrics and profiles on
// METRICS_PORT, which must never be public. The name must match the container's name,
// because Grafana uses it to go from a trace to its logs.
//
// LOG_LEVEL sets the log level. Traces are sent only when OTEL_EXPORTER_OTLP_ENDPOINT is
// set, but every log line has a trace ID either way.
func Start(ctx context.Context, service string) (*Telemetry, error) {
	version := environment("SERVICE_VERSION", "dev")
	level, levelError := parseLevel(environment("LOG_LEVEL", "info"))
	slog.SetDefault(slog.New(NewLogHandler(os.Stdout, level)).With("service", service, "version", version))
	if levelError != nil {
		slog.WarnContext(ctx, "unknown log level, using info", "error", levelError)
	}
	reportExportFailures()
	runtime.SetMutexProfileFraction(mutexProfileFraction)

	identity := resource.NewSchemaless(
		attribute.String("service.name", service),
		attribute.String("service.version", version),
	)
	telemetry := &Telemetry{registry: prometheus.NewRegistry()}
	if err := telemetry.startMetrics(identity); err != nil {
		return nil, fmt.Errorf("starting metrics: %w", err)
	}
	if err := telemetry.startTraces(ctx, identity); err != nil {
		return nil, fmt.Errorf("starting traces: %w", err)
	}
	if err := telemetry.serve(ctx, environment("METRICS_PORT", "9090")); err != nil {
		return nil, errors.Join(fmt.Errorf("starting operations server: %w", err), telemetry.Shutdown(ctx))
	}
	return telemetry, nil
}

// Shutdown sends what is still waiting. Call it after the service has stopped taking work.
func (t *Telemetry) Shutdown(ctx context.Context) error {
	failures := errors.Join(t.traces.Shutdown(ctx), t.metrics.Shutdown(ctx))
	if t.server != nil {
		failures = errors.Join(failures, t.server.Shutdown(ctx))
	}
	return failures
}

func (t *Telemetry) startMetrics(identity *resource.Resource) error {
	t.registry.MustRegister(
		collectors.NewGoCollector(),
		collectors.NewProcessCollector(collectors.ProcessCollectorOpts{}),
	)
	exporter, err := prometheusexporter.New(
		prometheusexporter.WithRegisterer(t.registry),
		prometheusexporter.WithoutScopeInfo(),
	)
	if err != nil {
		return err
	}
	t.metrics = sdkmetric.NewMeterProvider(
		sdkmetric.WithReader(exporter),
		sdkmetric.WithResource(identity),
		sdkmetric.WithView(metricView),
	)
	otel.SetMeterProvider(t.metrics)
	return nil
}

// The usual buckets, with two smaller ones, because most requests here take under 5 milliseconds.
var requestBuckets = []float64{
	0.001, 0.0025, 0.005, 0.01, 0.025, 0.05, 0.075, 0.1, 0.25, 0.5, 0.75, 1, 2.5, 5, 7.5, 10,
}

// SQLite usually answers in well under a millisecond, which the default buckets cannot show.
var databaseBuckets = []float64{0.0001, 0.00025, 0.0005, 0.001, 0.0025, 0.005, 0.01, 0.05, 0.1, 0.5, 1, 5}

// metricView applies to every OpenTelemetry metric. It drops labels that are not listed, because
// each new value starts a new series and libraries add values that a caller chooses.
func metricView(instrument sdkmetric.Instrument) (sdkmetric.Stream, bool) {
	stream := sdkmetric.Stream{
		Name:            instrument.Name,
		Description:     instrument.Description,
		Unit:            instrument.Unit,
		AttributeFilter: func(label attribute.KeyValue) bool { return metricLabels[label.Key] },
	}
	switch {
	case strings.HasSuffix(instrument.Name, ".body.size"):
		stream.Aggregation = sdkmetric.AggregationDrop{}
	case instrument.Name == "http.server.request.duration":
		stream.Aggregation = sdkmetric.AggregationExplicitBucketHistogram{Boundaries: requestBuckets}
	case instrument.Name == "db.client.operation.duration":
		stream.Aggregation = sdkmetric.AggregationExplicitBucketHistogram{Boundaries: databaseBuckets}
	}
	return stream, true
}

// Registry is where a service registers its own counters.
func (t *Telemetry) Registry() prometheus.Registerer { return t.registry }

func (t *Telemetry) serve(ctx context.Context, port string) error {
	listener, err := new(net.ListenConfig).Listen(ctx, "tcp", ":"+port)
	if err != nil {
		return err
	}
	t.server = &http.Server{Handler: t.operations(), ReadHeaderTimeout: 5 * time.Second}
	go func() {
		if err := t.server.Serve(listener); !errors.Is(err, http.ErrServerClosed) {
			slog.ErrorContext(ctx, "operations server stopped", "error", err)
		}
	}()
	return nil
}

// reportExportFailures keeps an unreachable trace store from filling the log.
func reportExportFailures() {
	occasionally := &rate.Sometimes{First: 1, Interval: 10 * time.Minute}
	otel.SetErrorHandler(otel.ErrorHandlerFunc(func(err error) {
		occasionally.Do(func() { slog.Warn("sending telemetry failed", "error", err) })
	}))
}

func environment(name, fallback string) string {
	if value := os.Getenv(name); value != "" {
		return value
	}
	return fallback
}
