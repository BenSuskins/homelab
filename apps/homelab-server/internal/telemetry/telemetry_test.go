package telemetry

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/prometheus/client_golang/prometheus"
	"go.opentelemetry.io/otel"
	"go.opentelemetry.io/otel/attribute"
	"go.opentelemetry.io/otel/codes"
	"go.opentelemetry.io/otel/metric/noop"
	"go.opentelemetry.io/otel/sdk/resource"
	sdktrace "go.opentelemetry.io/otel/sdk/trace"
	"go.opentelemetry.io/otel/sdk/trace/tracetest"
	tracenoop "go.opentelemetry.io/otel/trace/noop"
)

// recording holds everything that one test makes the service emit.
type recording struct {
	t         *testing.T
	telemetry *Telemetry
	logs      *bytes.Buffer
	spans     *tracetest.InMemoryExporter
}

func record(t *testing.T) recording {
	t.Helper()
	recorded := recording{
		t: t, logs: new(bytes.Buffer), spans: tracetest.NewInMemoryExporter(),
		telemetry: &Telemetry{registry: prometheus.NewRegistry()},
	}
	if err := recorded.telemetry.startMetrics(resource.Empty()); err != nil {
		t.Fatal(err)
	}
	recorded.telemetry.traces = sdktrace.NewTracerProvider(
		sdktrace.WithSpanProcessor(new(totalsProcessor)),
		sdktrace.WithSyncer(redactedExporter{recorded.spans}),
	)
	otel.SetTracerProvider(recorded.telemetry.traces)
	previous := slog.Default()
	slog.SetDefault(slog.New(NewLogHandler(recorded.logs, slog.LevelDebug)))
	t.Cleanup(func() {
		slog.SetDefault(previous)
		otel.SetTracerProvider(tracenoop.NewTracerProvider())
		otel.SetMeterProvider(noop.NewMeterProvider())
		if err := recorded.telemetry.Shutdown(context.Background()); err != nil {
			t.Error(err)
		}
	})
	return recorded
}

func (r recording) metrics() string {
	response := httptest.NewRecorder()
	r.telemetry.operations().ServeHTTP(response, httptest.NewRequest(http.MethodGet, "/metrics", nil))
	return response.Body.String()
}

func (r recording) wantMetrics(lines ...string) {
	r.t.Helper()
	metrics := r.metrics()
	for _, line := range lines {
		if !strings.Contains(metrics, line) {
			r.t.Errorf("missing %s in:\n%s", line, metrics)
		}
	}
}

func (r recording) lastLog() map[string]any {
	r.t.Helper()
	lines := strings.Split(strings.TrimSpace(r.logs.String()), "\n")
	var line map[string]any
	if err := json.Unmarshal([]byte(lines[len(lines)-1]), &line); err != nil {
		r.t.Fatalf("reading log %q: %v", r.logs, err)
	}
	return line
}

func (r recording) wantNoLeak() {
	r.t.Helper()
	spans, err := json.Marshal(r.spans.GetSpans())
	if err != nil {
		r.t.Fatal(err)
	}
	for name, text := range map[string]string{"logs": r.logs.String(), "metrics": r.metrics(), "traces": string(spans)} {
		if strings.Contains(text, "leak") {
			r.t.Errorf("personal data in %s:\n%s", name, text)
		}
	}
}

func serve(handler http.HandlerFunc, request *http.Request) *httptest.ResponseRecorder {
	router := chi.NewRouter()
	router.Use(Middleware("/health"))
	router.Get("/health", handler)
	router.Get("/people/{id}", handler)
	response := httptest.NewRecorder()
	router.ServeHTTP(response, request)
	return response
}

func TestRequestIsDescribedByItsRouteOnly(t *testing.T) {
	recorded := record(t)
	request := httptest.NewRequest(http.MethodGet, "http://leak-host/people/leak-id?token=leak-query", nil)
	request.Header.Set("Authorization", "Bearer leak-token")
	request.Header.Set("User-Agent", "leak-agent")
	request.RemoteAddr = "81.2.69.160:1234"
	response := serve(
		func(writer http.ResponseWriter, _ *http.Request) { writer.WriteHeader(http.StatusTeapot) },
		request,
	)

	recorded.wantNoLeak()
	recorded.wantMetrics(
		`http_server_request_duration_seconds_count{http_request_method="GET",http_response_status_code="418",http_route="/people/{id}"} 1`,
	)
	span := recorded.spans.GetSpans()[0]
	if span.Name != "GET /people/{id}" {
		t.Errorf("span name = %q", span.Name)
	}
	line := recorded.lastLog()
	if line["route"] != "/people/{id}" || line["level"] != "WARN" || line["status"] != float64(http.StatusTeapot) {
		t.Errorf("log = %v", line)
	}
	trace := span.SpanContext.TraceID().String()
	if line["trace_id"] != trace || response.Header().Get(TraceHeader) != trace {
		t.Errorf("trace %s, log %v, header %q", trace, line["trace_id"], response.Header().Get(TraceHeader))
	}
}

func TestUnknownRequestsShareOneSeries(t *testing.T) {
	recorded := record(t)
	serve(nil, httptest.NewRequest("LEAK", "/leak", nil))
	recorded.wantNoLeak()
	recorded.wantMetrics(`http_request_method="_OTHER",http_response_status_code="405",http_route="unmatched"`)
}

func TestCallerCannotChooseTheTrace(t *testing.T) {
	recorded := record(t)
	request := httptest.NewRequest(http.MethodGet, "/people/1", nil)
	request.Header.Set("Traceparent", "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-00")
	serve(func(http.ResponseWriter, *http.Request) {}, request)
	if id := recorded.spans.GetSpans()[0].SpanContext.TraceID().String(); id == "0af7651916cd43dd8448eb211c80319c" {
		t.Error("used the caller's trace ID")
	}
}

func TestHealthyProbeIsSilentAndFailingProbeIsLogged(t *testing.T) {
	recorded := record(t)
	probe := httptest.NewRequest(http.MethodGet, "/health", nil)
	serve(func(http.ResponseWriter, *http.Request) {}, probe)
	if recorded.logs.Len() != 0 || len(recorded.spans.GetSpans()) != 0 ||
		strings.Contains(recorded.metrics(), "http_server") {
		t.Errorf("healthy probe was recorded: %s", recorded.logs)
	}
	serve(
		func(writer http.ResponseWriter, _ *http.Request) { writer.WriteHeader(http.StatusServiceUnavailable) },
		probe,
	)
	if recorded.lastLog()["level"] != "ERROR" {
		t.Errorf("failing probe was not logged: %s", recorded.logs)
	}
}

func TestPanicIsLoggedAndAnswered(t *testing.T) {
	recorded := record(t)
	response := serve(func(http.ResponseWriter, *http.Request) {
		panic("https://example.com/leak")
	}, httptest.NewRequest(http.MethodGet, "/people/1", nil))
	if response.Code != http.StatusInternalServerError {
		t.Errorf("status = %d", response.Code)
	}
	if !strings.Contains(recorded.logs.String(), "telemetry_test.go") {
		t.Error("log has no stack")
	}
	if span := recorded.spans.GetSpans()[0]; span.Status.Code != codes.Error {
		t.Errorf("span status = %v", span.Status)
	}
	recorded.wantNoLeak()
}

func TestDependencyIsDescribedByItsNameOnly(t *testing.T) {
	recorded := record(t)
	var sent http.Header
	upstream := httptest.NewServer(http.HandlerFunc(func(writer http.ResponseWriter, request *http.Request) {
		sent = request.Header
		writer.WriteHeader(http.StatusBadGateway)
	}))
	defer upstream.Close()
	client := Client("weather", &http.Client{})
	serve(func(_ http.ResponseWriter, request *http.Request) {
		call(t, client, request.Context(), upstream.URL+"/leak?key=leak")
	}, httptest.NewRequest(http.MethodGet, "/people/1", nil))

	recorded.wantNoLeak()
	recorded.wantMetrics(
		`http_client_request_duration_seconds_count{dependency="weather",error_type="502",http_request_method="GET",http_response_status_code="502"} 1`,
		`http_server_request_duration_seconds_count{http_request_method="GET",http_response_status_code="200",http_route="/people/{id}"} 1`,
	)
	if sent.Get("Traceparent") != "" {
		t.Error("sent our trace ID to another service")
	}
	spans := recorded.spans.GetSpans()
	if spans[0].Name != "GET weather" || spans[0].Parent.SpanID() != spans[1].SpanContext.SpanID() {
		t.Errorf("dependency span %q is not part of the request", spans[0].Name)
	}
	if !strings.Contains(recorded.logs.String(), `"dependency":"weather"`) {
		t.Errorf("failure was not logged: %s", recorded.logs)
	}
}

func TestUnreachableDependencyIsCounted(t *testing.T) {
	recorded := record(t)
	client := Client("weather", &http.Client{Transport: failingTransport{}})
	request := httptest.NewRequest(http.MethodGet, "https://example.com/leak", nil)
	request.RequestURI = ""
	if response, err := client.Do(request); err == nil {
		t.Fatal(errors.Join(errors.New("expected a failure"), response.Body.Close()))
	}
	recorded.wantNoLeak()
	recorded.wantMetrics(`dependency="weather",error_type=`)
}

type failingTransport struct{}

func (failingTransport) RoundTrip(*http.Request) (*http.Response, error) {
	return nil, errors.New("refused by https://example.com/leak")
}

func call(t *testing.T, client *http.Client, ctx context.Context, address string) {
	t.Helper()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, address, nil)
	if err != nil {
		t.Fatal(err)
	}
	response, err := client.Do(request)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := io.Copy(io.Discard, response.Body); err != nil {
		t.Error(err)
	}
	if err := response.Body.Close(); err != nil {
		t.Error(err)
	}
}

func TestQueriesAreRecordedWithoutTheirArguments(t *testing.T) {
	recorded := record(t)
	database, err := OpenDatabase(":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		if err := database.Close(); err != nil {
			t.Error(err)
		}
	}()
	if err := WatchDatabase(database); err != nil {
		t.Fatal(err)
	}
	var answer string
	if err := database.QueryRowContext(context.Background(), "SELECT ?", "leak").Scan(&answer); err != nil {
		t.Fatal(err)
	}
	if _, err := database.ExecContext(context.Background(), "INSERT INTO missing VALUES (?)", "leak"); err == nil {
		t.Fatal("expected a failure")
	}
	recorded.wantNoLeak()
	recorded.wantMetrics(
		`db_client_operation_duration_seconds_count{db_operation_name="sql.conn.query"} 1`,
		`db_sql_connection_open`,
		`db_sql_connection_wait_duration_milliseconds_total`,
	)
	if query := attributeOf(recorded.spans.GetSpans()[0].Attributes, "db.query.text"); query != "SELECT ?" {
		t.Errorf("query = %q", query)
	}
}

func TestRequestLogShowsWhereTheTimeWent(t *testing.T) {
	recorded := record(t)
	upstream := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
		time.Sleep(20 * time.Millisecond)
	}))
	defer upstream.Close()
	database, err := OpenDatabase(":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		if err := database.Close(); err != nil {
			t.Error(err)
		}
	}()
	client := Client("weather", &http.Client{})
	serve(func(_ http.ResponseWriter, request *http.Request) {
		for range 3 {
			if _, err := database.ExecContext(request.Context(), "SELECT 1"); err != nil {
				t.Error(err)
			}
		}
		call(t, client, request.Context(), upstream.URL)
	}, httptest.NewRequest(http.MethodGet, "/people/1", nil))

	line := recorded.lastLog()
	if line["db_calls"] != 3.0 || line["dependency_calls"] != 1.0 {
		t.Errorf("log = %v", line)
	}
	if spent, _ := line["dependency_ms"].(float64); spent < 20 {
		t.Errorf("dependency_ms = %v", spent)
	}
}

func attributeOf(attributes []attribute.KeyValue, key attribute.Key) string {
	for _, item := range attributes {
		if item.Key == key {
			return item.Value.AsString()
		}
	}
	return ""
}

func TestWorkerFailureIsTracedCountedAndLogged(t *testing.T) {
	recorded := record(t)
	Work(
		context.Background(),
		"reminders",
		func(context.Context) error { return errors.New("sending to leak@example.com") },
	)
	Work(context.Background(), "reminders", func(context.Context) error { return nil })
	recorded.wantNoLeak()
	recorded.wantMetrics(
		`worker_run_duration_seconds_count{outcome="error",worker="reminders"} 1`,
		`worker_run_duration_seconds_count{outcome="success",worker="reminders"} 1`,
		`log_messages_total{level="ERROR"} 1`,
	)
	if recorded.lastLog()["trace_id"] != recorded.spans.GetSpans()[0].SpanContext.TraceID().String() {
		t.Error("log does not link to the trace")
	}
}

func TestStartServesMetricsAndProfilesPrivately(t *testing.T) {
	previous := slog.Default()
	t.Cleanup(func() { slog.SetDefault(previous) })
	t.Setenv("METRICS_PORT", "0")
	t.Setenv("SERVICE_VERSION", "abc123")
	telemetry, err := Start(context.Background(), "example")
	if err != nil {
		t.Fatal(err)
	}
	for path, want := range map[string]string{
		"/metrics":                       `service_version="abc123"`,
		"/debug/pprof/":                  "goroutine",
		"/debug/pprof/heap?debug=1":      "heap profile",
		"/debug/pprof/profile?seconds=1": "",
	} {
		response := httptest.NewRecorder()
		telemetry.operations().ServeHTTP(response, httptest.NewRequest(http.MethodGet, path, nil))
		if response.Code != http.StatusOK || !strings.Contains(response.Body.String(), want) {
			t.Errorf("%s: status %d, missing %q", path, response.Code, want)
		}
	}
	if err := telemetry.Shutdown(context.Background()); err != nil {
		t.Error(err)
	}
}

func BenchmarkMiddleware(b *testing.B) {
	previous := slog.Default()
	slog.SetDefault(slog.New(NewLogHandler(io.Discard, slog.LevelInfo)))
	otel.SetTracerProvider(sdktrace.NewTracerProvider(sdktrace.WithSpanProcessor(new(totalsProcessor))))
	b.Cleanup(func() {
		slog.SetDefault(previous)
		otel.SetTracerProvider(tracenoop.NewTracerProvider())
	})
	router := chi.NewRouter()
	router.Use(Middleware())
	router.Get("/people/{id}", func(http.ResponseWriter, *http.Request) {})
	request := httptest.NewRequest(http.MethodGet, "/people/1", nil)
	for b.Loop() {
		router.ServeHTTP(httptest.NewRecorder(), request)
	}
}
