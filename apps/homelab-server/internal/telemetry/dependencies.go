package telemetry

import (
	"database/sql"
	"log/slog"
	"net/http"
	"time"

	"github.com/XSAM/otelsql"
	"go.opentelemetry.io/contrib/instrumentation/net/http/otelhttp"
	"go.opentelemetry.io/otel/trace"
	_ "modernc.org/sqlite" // The driver that OpenDatabase names.
)

// Transport records calls to another service under the name of what it provides, such as
// "weather". The address is never recorded. A nil base uses http.DefaultTransport.
func Transport(dependency string, base http.RoundTripper) http.RoundTripper {
	if base == nil {
		base = http.DefaultTransport
	}
	return dependencyTransport{
		name: dependency,
		next: otelhttp.NewTransport(
			base,
			otelhttp.WithPropagators(isolated),
			otelhttp.WithSpanOptions(trace.WithAttributes(keyDependency.String(dependency))),
			otelhttp.WithSpanNameFormatter(func(_ string, request *http.Request) string {
				return knownMethod(request.Method) + " " + dependency
			}),
		),
	}
}

// Client returns a copy of client that records its calls.
func Client(dependency string, client *http.Client) *http.Client {
	observed := *client
	observed.Transport = Transport(dependency, client.Transport)
	return &observed
}

type dependencyTransport struct {
	name string
	next http.RoundTripper
}

func (d dependencyTransport) RoundTrip(request *http.Request) (*http.Response, error) {
	labels := new(otelhttp.Labeler)
	labels.Add(keyDependency.String(d.name))
	ctx := otelhttp.ContextWithClientLabeler(request.Context(), labels)
	started := time.Now()
	response, err := d.next.RoundTrip(request.WithContext(ctx))

	details := []any{"dependency", d.name, "duration_ms", time.Since(started).Milliseconds()}
	switch {
	case ctx.Err() != nil:
		// The caller gave up or ran out of time, and reports that itself.
	case err != nil:
		slog.WarnContext(ctx, "dependency request failed", append(details, "error", err)...)
	case response.StatusCode >= http.StatusBadRequest:
		slog.WarnContext(ctx, "dependency request failed", append(details, "status", response.StatusCode)...)
	}
	return response, err
}

var databaseSystem = otelsql.WithAttributes(keyDatabase.String("sqlite"))

// OpenDatabase opens a SQLite database whose queries are traced and timed. Spans hold the SQL
// but never its arguments, so always pass values as arguments.
func OpenDatabase(source string) (*sql.DB, error) {
	return otelsql.Open("sqlite", source, databaseSystem, otelsql.WithSpanOptions(otelsql.SpanOptions{
		DisableErrSkip:       true,
		OmitConnResetSession: true,
		OmitConnPrepare:      true,
		OmitConnectorConnect: true,
		OmitRows:             true,
	}))
}

// WatchDatabase reports how many connections are open and how long queries wait for one.
// Call it once, for the database that the service keeps open.
func WatchDatabase(database *sql.DB) error {
	_, err := otelsql.RegisterDBStatsMetrics(database, databaseSystem)
	return err
}
