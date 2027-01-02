package telemetry

import (
	"context"
	"io"
	"log/slog"

	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/metric"
	"go.opentelemetry.io/otel/trace"
)

type logHandler struct {
	slog.Handler
	messages metric.Int64Counter
}

// NewLogHandler writes JSON lines with personal data hidden. It adds the trace and span that the
// context belongs to, and counts lines by level.
func NewLogHandler(output io.Writer, level slog.Leveler) slog.Handler {
	messages, err := otel.Meter(scope).Int64Counter(
		"log.messages",
		metric.WithDescription("Log lines written, by level."),
	)
	if err != nil {
		otel.Handle(err)
	}
	return logHandler{
		Handler:  slog.NewJSONHandler(output, &slog.HandlerOptions{Level: level, ReplaceAttr: redact}),
		messages: messages,
	}
}

func (h logHandler) Handle(ctx context.Context, record slog.Record) error {
	h.messages.Add(ctx, 1, metric.WithAttributes(keyLevel.String(record.Level.String())))
	if span := trace.SpanContextFromContext(ctx); span.IsValid() {
		record = record.Clone()
		record.AddAttrs(
			slog.String("trace_id", span.TraceID().String()),
			slog.String("span_id", span.SpanID().String()),
		)
	}
	return h.Handler.Handle(ctx, record)
}

func (h logHandler) WithAttrs(attributes []slog.Attr) slog.Handler {
	return logHandler{Handler: h.Handler.WithAttrs(attributes), messages: h.messages}
}

func (h logHandler) WithGroup(name string) slog.Handler {
	return logHandler{Handler: h.Handler.WithGroup(name), messages: h.messages}
}

// Refused logs a failed sign-in or a refused permission. The reason must never say who asked.
func Refused(ctx context.Context, reason string) {
	slog.WarnContext(ctx, "access refused", "reason", reason)
}

func parseLevel(text string) (slog.Level, error) {
	var level slog.Level
	err := level.UnmarshalText([]byte(text))
	return level, err
}
