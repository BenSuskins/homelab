package telemetry

import (
	"context"
	"log/slog"
	"sync"
	"time"

	"go.opentelemetry.io/otel/attribute"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"go.opentelemetry.io/otel/trace"
)

// total is how often a request waited for something, and for how long. Waits that overlap are
// added together, so it can be longer than the request.
type total struct {
	count int
	time  time.Duration
}

func (t *total) add(duration time.Duration) {
	t.count++
	t.time += duration
}

// totals add up what one request waited for, so that its log line shows where the time went.
type totals struct {
	mutex                  sync.Mutex
	database, dependencies total
}

type totalsKey struct{}

func withTotals(ctx context.Context) (context.Context, *totals) {
	request := new(totals)
	return context.WithValue(ctx, totalsKey{}, request), request
}

func (t *totals) attributes() []slog.Attr {
	t.mutex.Lock()
	defer t.mutex.Unlock()
	return []slog.Attr{
		slog.Int("db_calls", t.database.count),
		slog.Int64("db_ms", t.database.time.Milliseconds()),
		slog.Int("dependency_calls", t.dependencies.count),
		slog.Int64("dependency_ms", t.dependencies.time.Milliseconds()),
	}
}

// totalsProcessor adds each finished database and dependency span to the request it belongs to.
type totalsProcessor struct {
	waiting sync.Map // From span ID to the *totals of its request.
}

func (t *totalsProcessor) OnStart(ctx context.Context, span sdktrace.ReadWriteSpan) {
	if request, found := ctx.Value(totalsKey{}).(*totals); found && span.SpanKind() == trace.SpanKindClient {
		t.waiting.Store(span.SpanContext().SpanID(), request)
	}
}

func (t *totalsProcessor) OnEnd(span sdktrace.ReadOnlySpan) {
	value, found := t.waiting.LoadAndDelete(span.SpanContext().SpanID())
	if !found {
		return
	}
	request, _ := value.(*totals)
	request.mutex.Lock()
	defer request.mutex.Unlock()
	duration := span.EndTime().Sub(span.StartTime())
	if hasAttribute(span, keyDatabase) {
		request.database.add(duration)
	} else {
		request.dependencies.add(duration)
	}
}

func (*totalsProcessor) Shutdown(context.Context) error { return nil }

func (*totalsProcessor) ForceFlush(context.Context) error { return nil }

func hasAttribute(span sdktrace.ReadOnlySpan, key attribute.Key) bool {
	for _, item := range span.Attributes() {
		if item.Key == key {
			return true
		}
	}
	return false
}
