package telemetry

import (
	"context"
	"os"

	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/exporters/otlp/otlptrace/otlptracehttp"
	"go.opentelemetry.io/otel/sdk/resource"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
)

func (t *Telemetry) startTraces(ctx context.Context, identity *resource.Resource) error {
	options := []sdktrace.TracerProviderOption{
		sdktrace.WithResource(identity),
		sdktrace.WithSpanProcessor(new(totalsProcessor)),
	}
	if os.Getenv("OTEL_EXPORTER_OTLP_ENDPOINT") != "" {
		exporter, err := otlptracehttp.New(ctx)
		if err != nil {
			return err
		}
		options = append(options, sdktrace.WithBatcher(redactedExporter{exporter}))
	}
	t.traces = sdktrace.NewTracerProvider(options...)
	otel.SetTracerProvider(t.traces)
	return nil
}

// redactedExporter drops every attribute that is not known to be safe, and scrubs the rest.
type redactedExporter struct{ sdktrace.SpanExporter }

func (r redactedExporter) ExportSpans(ctx context.Context, spans []sdktrace.ReadOnlySpan) error {
	redacted := make([]sdktrace.ReadOnlySpan, len(spans))
	for index, span := range spans {
		redacted[index] = redactedSpan{span}
	}
	return r.SpanExporter.ExportSpans(ctx, redacted)
}

type redactedSpan struct{ sdktrace.ReadOnlySpan }

func (r redactedSpan) Attributes() []attribute.KeyValue {
	return redactAttributes(r.ReadOnlySpan.Attributes())
}

func (r redactedSpan) Events() []sdktrace.Event {
	events := make([]sdktrace.Event, 0, len(r.ReadOnlySpan.Events()))
	for _, event := range r.ReadOnlySpan.Events() {
		event.Attributes = redactAttributes(event.Attributes)
		events = append(events, event)
	}
	return events
}

func (r redactedSpan) Status() sdktrace.Status {
	status := r.ReadOnlySpan.Status()
	status.Description = Scrub(status.Description)
	return status
}

func redactAttributes(attributes []attribute.KeyValue) []attribute.KeyValue {
	safe := make([]attribute.KeyValue, 0, len(attributes))
	for _, item := range attributes {
		if !spanAttributes[item.Key] {
			continue
		}
		if item.Value.Type() == attribute.STRING && item.Key != "db.query.text" {
			item.Value = attribute.StringValue(Scrub(item.Value.AsString()))
		}
		safe = append(safe, item)
	}
	return safe
}
