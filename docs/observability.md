# Observability and production diagnostics

The API writes structured JSON to stdout and instruments requests, SQL commands and runtime metrics. Set an OTLP destination to export traces and metrics. The optional [Compose overlay](../compose.observability.yaml) routes the data to a local Collector, Prometheus, Grafana and Jaeger.

## Signals and privacy

| Signal | What to use |
| --- | --- |
| Logs | Read the JSON completion event for method, route template, status, elapsed milliseconds and request ID. For an unexpected error, find the error event with the same request ID. Its exception type describes the failure class. Console startup events include service, environment, version and available build metadata. |
| Metrics | Start with **RED** for requests, errors and duration. Use **USE** for resource utilization, saturation and errors. The local dashboard shows memory, GC, thread count and queue length available to the process. Host CPU, disk saturation and subsystem errors require additional instrumentation. |
| Traces | Find the log's W3C Trace ID in Jaeger. A span is one operation with its own Span ID. Related spans share a Trace ID. The HTTP server span is the parent of SQL client command spans when they run in that request. HTTP `traceparent` carries the trace, current span and sampling flag. |

`ProblemDetails.traceId` retains ASP.NET's activity ID, with the request identifier as a fallback. Find the exact value under `Properties.ProblemTraceId` in the exception event and use its top-level `TraceId` for a Jaeger lookup. A trace can be absent when unsampled, dropped or expired.

The API sends safe startup and request events to Serilog. ASP.NET request/error pipelines, EF Core and SqlClient log categories are excluded from stdout. SQL text, parameters, raw paths, query strings, headers and exception messages are excluded from exported span attributes. The API leaves exception-event recording disabled and removes status descriptions and trace state. The Web access log emits time, status and duration. Per-request Web error text is suppressed so proxy failures can be diagnosed via HTTP status and API logs without raw URIs. Inspect the resource attributes and any new instrumentations before allowing external export.

Successful liveness/readiness logs are Debug. Failed probes stay visible. Set `OpsForge__Observability__MinimumLogLevel` to a Serilog level such as `Debug` or `Warning` to change filtering. Health checks answer whether the process and database can serve traffic. They continue to run even when telemetry delivery fails.

## Export

The OpenTelemetry SDK creates and samples telemetry in the process. OTLP is the HTTP/protobuf format and transport here. The Collector receives it, bounds its queues and delivers metrics to the Prometheus scrape endpoint and sampled traces to Jaeger. The API makes no business HTTP calls. Export continues on background processors with a 512-span queue, batches of up to 128, two-second transport timeouts and a ten-second metric export interval. Shutdown waits within the SDK's bounded exporter behavior. Dropped telemetry is expected when a destination is offline or buffers fill.

`OpsForge__Observability__OtlpEndpoint` accepts an HTTP(S) origin, with export off when unset. No endpoint, credentials or URL parameters are inferred from the request. `OpsForge__Observability__TraceSampleRate` defaults to 0.1 for root traces and respects the sampled flag of incoming W3C parents. The local overlay sets it to 1 for repeatable exercises. Sampling controls trace volume. Logs and aggregate metrics do not depend on trace sampling. A later Azure Monitor or Application Insights integration can receive telemetry through an approved Collector configuration with its own access, retention and cost policy.

## Metrics and dashboard

The dashboards use Prometheus' underscore and unit suffix translation. `http_route=~"/?api/.*"` selects matched application routes for RED, including the version endpoint. Health probes and unmatched paths remain outside that denominator. 5xx percentage counts server errors among those matching responses. Readiness is counted separately.

| OpenTelemetry instrument | Prometheus series used | Units and dimensions |
| --- | --- | --- |
| `http.server.request.duration` | `http_server_request_duration_seconds_{count,bucket}` | Seconds with method, route template and response status. Buckets end at 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5 and 10 seconds, plus infinity. |
| `http.server.active_requests` | `http_server_active_requests` | Concurrent requests by bounded method. This framework instrument includes operational traffic. |
| `db.client.operation.duration` | `db_client_operation_duration_seconds_{count,bucket}` | SQL command duration in seconds by database system. Buckets end at 0.001, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5 and 10 seconds, plus infinity. Connection opening failures can precede command instrumentation. |
| `opsforge.readiness.checks` | `opsforge_readiness_checks_total` | Counter of `healthy` and `unhealthy` responses. |
| `dotnet.process.memory.working_set`, `dotnet.gc.collections` | `dotnet_process_memory_working_set_bytes`, `dotnet_gc_collections_total` | Process bytes and cumulative collections by generation. |
| `dotnet.thread_pool.thread.count`, `dotnet.thread_pool.queue.length` | `dotnet_thread_pool_thread_count`, `dotnet_thread_pool_queue_length` | Worker threads and queued work items. |

A counter is cumulative, so PromQL derives a per-second rate over a range. A gauge reports a sampled level. A histogram counts measurements in buckets. The dashboard aggregates buckets before estimating p50, p95 and p99. Tail latency is approximate with sparse traffic or wide buckets. Wait for multiple samples before interpreting rates. Empty or insufficient data remains visible as absent data. HTTP and SQL views discard unrelated attributes and bound their series counts. IDs, exception text and raw URLs are never metric dimensions.

An illustrative **SLI** is the fraction of matched API responses below HTTP 500. An example **SLO** is 99.5% over a rolling 30 days, alongside a p95 latency objective established from representative load. An **SLA** is a commitment to users with an agreed scope and consequences. The local exercise supplies no measurement for these objectives.

## Isolated exercises

From the repository root, use a local Linux amd64 Docker Engine and PowerShell 7.5+. Review the SQL Server Developer license. The command creates a random Compose project, verifies normally served traffic and correlated SQL spans, pauses SQL and the Collector separately, then removes only the project's disposable database volume and containers.

```powershell
pwsh -NoProfile -File ./scripts/verification/Test-Observability.ps1 -AcceptSqlEula
```

Ports 18091 (Web), 13001 (Grafana) and 16687 (Jaeger) are loopback defaults for the exercise. Override them with the script's port arguments if needed. The exercise creates an incident and verifies the recovered row after SQL restarts. It polls liveness, readiness, Jaeger and Prometheus with bounded requests and retry windows. It checks continued availability during a Collector outage and new traces after recovery. Keep the existing Compose project separate from any exercise.

For exploration, from the repository root use a separate project. The ordinary SQL values come from the local .env described in [development](development.md). Supply the Grafana admin password through a masked prompt and sign in as `admin`. Grafana is on http://127.0.0.1:3000 and Jaeger is on http://127.0.0.1:16686 by default. Generate traffic by listing incidents and changing test rows through the Web UI, then inspect the dashboard and one trace.

```powershell
$env:OPSFORGE_GRAFANA_ADMIN_PASSWORD = Read-Host 'Local Grafana admin password' -MaskInput
docker compose -p opsforge-observability -f compose.yaml -f compose.observability.yaml up --build --wait --wait-timeout 240
docker compose -p opsforge-observability -f compose.yaml -f compose.observability.yaml logs --tail 60 api web collector
# Stop containers and retain the separate exploration project's SQL data.
docker compose -p opsforge-observability -f compose.yaml -f compose.observability.yaml down
Remove-Item Env:OPSFORGE_GRAFANA_ADMIN_PASSWORD
```

Set the Grafana password for a later `down` invocation if the shell variable has already been removed. Add `--volumes` only when intentionally removing the isolated exploration project and its data. Diagnostic storage is temporary. Prometheus caps retention at six hours and 128 MB of storage blocks, with an additional filesystem limit. Jaeger holds up to 3,000 traces in memory. Stopping either service loses its temporary data. Only Grafana and Jaeger publish diagnostics ports, on loopback. Jaeger has no standalone login in this local profile. Keep the overlay local. Treat the four pinned diagnostic images as a separate review scope from the three release images.

The initial Trivy 0.77.0 assessment used its 2026-12-10 database. It reported 0 findings for Collector, 16 for Prometheus, 47 for Jaeger and 169 for Grafana. Jaeger had 13 results and Grafana had 10 results meeting the severity/fix threshold used for release images, including Alpine packages and Go dependencies. Keep both services loopback-only and review updated upstream digests and fresh scan results before wider use.

For HTTP errors, use status, route and request IDs to locate the safe application event. During SQL outages, compare liveness and readiness, then inspect dependency timings and SQL service health. For slow responses, check route p95/p99, active requests and thread-pool queue length before following a representative trace. For exporter failures, check Collector status and delivery errors while measuring API availability independently.

For deeper process inspection use `dotnet-counters monitor --process-id <pid>`, `dotnet-trace collect --process-id <pid> --duration 00:00:15`, or `dotnet-dump collect --process-id <pid>` on an authorized local development process running as the same user. Runtime images omit SDK and diagnostic tools. Plan any live environment access separately. Traces and dumps can contain sensitive data and require restricted handling and deletion.
