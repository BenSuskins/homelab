# Telemetry

Logs, metrics, trace IDs and profiles for a Go service. Every service has the same copy.
Edit the original in the private `repo-templates` repo, never a copy.

| Need | Use |
|------|-----|
| Start and stop | `Start(ctx, "<container name>")` in startup, then `Shutdown` after the server stops |
| Requests | `router.Use(telemetry.Middleware("/health"))`, before any other middleware |
| A call to another service | `telemetry.Client("weather", client)`, named after what it provides |
| SQLite | `telemetry.OpenDatabase(source)`, then `telemetry.WatchDatabase(database)` once |
| A background worker | `telemetry.Work(ctx, "reminders", run)` |
| A failed sign-in or refused permission | `telemetry.Refused(ctx, "invalid token")`, without saying who |
| Your own counters | Register them on `Registry()` |
| Logs | `slog.InfoContext(ctx, "fixed message", "snake_case", value)` |

## Settings

| Variable | Default | Purpose |
|----------|---------|---------|
| `LOG_LEVEL` | `info` | `debug`, `info`, `warn` or `error` |
| `METRICS_PORT` | `9090` | Private port for `/metrics` and `/debug/pprof/`. Never expose it |
| `SERVICE_VERSION` | `dev` | The commit, set when the image is built |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | | Sends traces to a trace store. Nothing is sent when empty |

## Finding a problem

Every response except a health check has an `X-Trace-Id` header. Search for it in Loki:

```
{container="<container name>"} | json | trace_id="<id>"
```

The `http request` line says how long the request spent in the database (`db_ms`) and in
other services (`dependency_ms`). Waits that overlap are added together.

## Profiling

From the home network, with the host's port for the service:

```bash
go tool pprof "http://<host>:<port>/debug/pprof/profile?seconds=30"   # CPU
go tool pprof "http://<host>:<port>/debug/pprof/heap"                 # Memory
curl -s "http://<host>:<port>/debug/pprof/goroutine?debug=2"          # What is stuck
```

## Personal data

Never log a person, their ID, or anything they typed. Redaction is a safety net: it hides
fields with a sensitive name, and emails, tokens, phone numbers, coordinates, public IP
addresses and URL paths inside text. It cannot recognise a name.

A new metric label or span attribute is dropped until it is listed in `attributes.go`.
