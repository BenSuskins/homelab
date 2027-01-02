package telemetry

import (
	"context"
	"log/slog"
	"time"

	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/codes"
	"go.opentelemetry.io/otel/metric"
	"go.opentelemetry.io/otel/trace"
)

// Work runs one pass of a background worker in its own trace. It times the pass and logs a failure.
func Work(ctx context.Context, worker string, run func(context.Context) error) {
	duration, err := otel.Meter(scope).Float64Histogram(
		"worker.run.duration",
		metric.WithUnit("s"),
		metric.WithDescription("Duration of one pass of a background worker."),
		metric.WithExplicitBucketBoundaries(0.001, 0.005, 0.01, 0.05, 0.1, 0.5, 1, 5, 10, 30),
	)
	if err != nil {
		otel.Handle(err)
	}
	ctx, span := otel.Tracer(scope).Start(
		ctx, "work "+worker, trace.WithNewRoot(), trace.WithAttributes(keyWorker.String(worker)),
	)
	defer span.End()

	started := time.Now()
	failure := run(ctx)
	outcome := "success"
	switch {
	case failure != nil && ctx.Err() == context.Canceled:
		outcome = "cancelled"
	case failure != nil:
		outcome = "error"
		span.SetStatus(codes.Error, failure.Error())
		slog.ErrorContext(ctx, "worker failed", "worker", worker, "error", failure)
	}
	span.SetAttributes(keyOutcome.String(outcome))
	duration.Record(
		ctx, time.Since(started).Seconds(),
		metric.WithAttributes(keyWorker.String(worker), keyOutcome.String(outcome)),
	)
}
