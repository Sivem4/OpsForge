using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net;
using System.Text.Json;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;
using OpenTelemetry;
using OpenTelemetry.Exporter;
using OpenTelemetry.Metrics;
using OpenTelemetry.Trace;
using OpsForge.Api.Operations;
using Serilog;
using Serilog.Core;
using Serilog.Events;
using Serilog.Extensions.Logging;
using Serilog.Formatting.Json;

namespace OpsForge.Api.Tests;

public sealed class ObservabilityTests
{
    private const string Sensitive = "synthetic-private-value";

    [Fact]
    public async Task Http_failure_correlates_problem_details_json_logs_and_sanitized_span()
    {
        var logs = new JsonCapture();
        using var serilog = RequestDiagnostics.ConfigureJson(new LoggerConfiguration(), "Test",
            new ReleaseMetadata("0.1.0", null, null)).WriteTo.Sink(logs).CreateLogger();
        using var loggerFactory = new SerilogLoggerFactory(serilog);
        var traceId = ActivityTraceId.CreateRandom();
        var spans = new ActivityCapture(traceId);
        using var server = new TestApiFactory().WithWebHostBuilder(builder => builder.ConfigureTestServices(services =>
        {
            services.AddSingleton(loggerFactory.CreateLogger<RequestDiagnostics>());
            services.ConfigureOpenTelemetryTracerProvider((_, tracing) => tracing.AddProcessor(spans));
        }));
        using var client = server.CreateClient();
        var parent = ActivitySpanId.CreateRandom();
        using var request = new HttpRequestMessage(HttpMethod.Get, $"/api/incidents/12345?probe={Sensitive}");
        request.Headers.Add("traceparent", $"00-{traceId}-{parent}-01");
        request.Headers.Add("tracestate", $"fixture={Sensitive}");
        request.Headers.TryAddWithoutValidation("Authorization", $"Bearer {Sensitive}");
        request.Headers.TryAddWithoutValidation("Cookie", $"example={Sensitive}");
        using var response = await client.SendAsync(request, TestContext.Current.CancellationToken);
        var body = await response.Content.ReadAsStringAsync(TestContext.Current.CancellationToken);
        Assert.Equal(HttpStatusCode.InternalServerError, response.StatusCode);
        var requestId = JsonSerializer.Deserialize<JsonElement>(body).GetProperty("traceId").GetString();
        Assert.NotEmpty(requestId!);

        var span = await spans.Completion.Task.WaitAsync(TimeSpan.FromSeconds(5), TestContext.Current.CancellationToken);
        Assert.Equal(parent, span.ParentSpanId);
        Assert.Equal("GET /api/incidents/{id:int:min(1)}", span.DisplayName);
        Assert.Equal(500, span.GetTagItem("http.response.status_code"));
        Assert.Null(span.TraceStateString);
        Assert.Empty(span.Events);
        Assert.All(span.TagObjects, tag => Assert.Contains(tag.Key,
            new[] { "http.route", "http.request.method", "http.response.status_code" }));

        var correlated = logs.Lines.Where(line => line.Contains(traceId.ToString(), StringComparison.Ordinal))
            .Select(line => JsonSerializer.Deserialize<JsonElement>(line)).ToArray();
        Assert.Equal(2, correlated.Length);
        var failure = Assert.Single(correlated, entry => entry.GetProperty("Level").GetString() == "Error");
        Assert.Equal("InvalidOperationException", failure.GetProperty("Properties").GetProperty("ExceptionType").GetString());
        Assert.Equal(requestId, failure.GetProperty("Properties").GetProperty("ProblemTraceId").GetString());
        var completion = Assert.Single(correlated, entry => entry.GetProperty("Level").GetString() == "Warning");
        Assert.Equal("/api/incidents/{id:int:min(1)}", completion.GetProperty("Properties").GetProperty("Route").GetString());
        var localRequestId = failure.GetProperty("Properties").GetProperty("RequestId").GetString();
        Assert.All(correlated, entry =>
        {
            Assert.Equal(span.SpanId.ToString(), entry.GetProperty("SpanId").GetString());
            Assert.Equal(localRequestId, entry.GetProperty("Properties").GetProperty("RequestId").GetString());
            Assert.False(entry.GetProperty("Properties").TryGetProperty("RequestPath", out _));
        });
        Assert.DoesNotContain(Sensitive, body);
        Assert.DoesNotContain(Sensitive, string.Join("\n", logs.Lines));
        Assert.DoesNotContain("/api/incidents/12345", string.Join("\n", logs.Lines));
        Assert.DoesNotContain("SQL connections are disabled", string.Join("\n", logs.Lines));
    }

    [Fact]
    public async Task Metrics_keep_only_bounded_dimensions_and_track_readiness_with_export_disabled()
    {
        var measurements = new MetricCapture();
        using var server = new TestApiFactory().WithWebHostBuilder(builder => builder.ConfigureTestServices(services =>
            services.ConfigureOpenTelemetryMeterProvider((_, metrics) =>
                metrics.AddReader(new BaseExportingMetricReader(measurements)))));
        using var client = server.CreateClient();
        using var live = await client.GetAsync("/health/live", TestContext.Current.CancellationToken);
        using var ready = await client.GetAsync("/health/ready", TestContext.Current.CancellationToken);
        using var version = await client.GetAsync($"/api/version?value={Sensitive}", TestContext.Current.CancellationToken);
        using var failed = await client.GetAsync("/api/incidents/12345", TestContext.Current.CancellationToken);
        Assert.Equal(HttpStatusCode.OK, live.StatusCode);
        Assert.Equal(HttpStatusCode.ServiceUnavailable, ready.StatusCode);
        Assert.Equal(HttpStatusCode.OK, version.StatusCode);
        Assert.Equal(HttpStatusCode.InternalServerError, failed.StatusCode);
        Assert.True(server.Services.GetRequiredService<MeterProvider>().ForceFlush(2000));

        var requests = measurements.Points.Where(point => point.Name == "http.server.request.duration").ToArray();
        Assert.Contains(requests, point => point.Tags.Any(tag => tag.Key == "http.route" &&
            tag.Value is string route && route.TrimStart('/') == "api/version"));
        Assert.Contains(requests, point => point.Tags.Any(tag => tag.Key == "http.response.status_code" && tag.Value is 500) &&
            point.Tags.Any(tag => tag.Key == "http.route" && tag.Value is string route &&
                route.TrimStart('/') == "api/incidents/{id:int:min(1)}"));
        Assert.All(requests, point => Assert.All(point.Tags, tag => Assert.Contains(tag.Key,
            new[] { "http.request.method", "http.route", "http.response.status_code" })));
        Assert.Contains(measurements.Points, point => point.Name == "http.server.active_requests");
        Assert.Contains(measurements.Points, point => point.Name == "dotnet.thread_pool.thread.count");
        Assert.Contains(measurements.Points, point => point.Name == "opsforge.readiness.checks" &&
            point.Tags is [{ Key: "outcome", Value: "unhealthy" }]);
        Assert.DoesNotContain(Sensitive, JsonSerializer.Serialize(measurements.Points));
    }

    [Fact]
    public void Sql_span_privacy_keeps_parentage_without_query_or_error_text()
    {
        using var parent = new Activity("http").SetIdFormat(ActivityIdFormat.W3C).Start();
        using var sql = new Activity(Sensitive).Start();
        sql.SetTag("db.system.name", "microsoft.sql_server")
            .SetTag("db.query.text", Sensitive).SetTag("db.query.parameter.password", Sensitive)
            .SetTag("db.namespace", Sensitive).SetTag("server.address", Sensitive)
            .SetStatus(ActivityStatusCode.Error, Sensitive);
        using var sanitizer = new SanitizeActivity();
        sanitizer.OnEnd(sql);

        Assert.Equal(parent.TraceId, sql.TraceId);
        Assert.Equal(parent.SpanId, sql.ParentSpanId);
        Assert.Equal("SQL command", sql.DisplayName);
        Assert.Equal(ActivityStatusCode.Error, sql.Status);
        Assert.Null(sql.StatusDescription);
        Assert.Equal("db.system.name", Assert.Single(sql.TagObjects).Key);
    }

    [Fact]
    public async Task Otlp_destination_failure_does_not_prevent_later_requests()
    {
        var cancellation = TestContext.Current.CancellationToken;
        var builder = WebApplication.CreateBuilder();
        builder.WebHost.UseTestServer();
        builder.Configuration.AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["OpsForge:Observability:OtlpEndpoint"] = "http://localhost:4318",
            ["OpsForge:Observability:TraceSampleRate"] = "1"
        });
        using var unavailable = new UnavailableCollector();
        using var transport = new HttpClient(unavailable, disposeHandler: false);
        var traceId = ActivityTraceId.CreateRandom();
        var spans = new ActivityCapture(traceId);
        Telemetry.AddTelemetry(builder, new ReleaseMetadata("0.1.0", null, null));
        builder.Services.ConfigureOpenTelemetryTracerProvider((_, tracing) => tracing.AddProcessor(spans));
        builder.Services.PostConfigureAll<OtlpExporterOptions>(options => options.HttpClientFactory = () => transport);
        await using var app = builder.Build();
        app.MapGet("/first", () => "ok");
        app.MapGet("/later", () => "still healthy");
        await app.StartAsync(cancellation);
        using var client = app.GetTestClient();
        using var request = new HttpRequestMessage(HttpMethod.Get, "/first");
        request.Headers.Add("traceparent", $"00-{traceId}-{ActivitySpanId.CreateRandom()}-01");
        using var first = await client.SendAsync(request, cancellation);
        Assert.Equal("ok", await first.Content.ReadAsStringAsync(cancellation));
        await spans.Completion.Task.WaitAsync(TimeSpan.FromSeconds(5), cancellation);
        app.Services.GetRequiredService<TracerProvider>().ForceFlush(4000);
        Assert.Contains("/v1/traces", unavailable.Attempts);
        Assert.Equal("still healthy", await client.GetStringAsync("/later", cancellation));
    }

    [Theory]
    [InlineData("https://user:private@example.test")]
    [InlineData("http://collector:4318/collect")]
    [InlineData("http://collector:4318/?secret=private")]
    public void Invalid_export_destinations_are_rejected_without_echoing_configuration(string value)
    {
        var error = Assert.Throws<InvalidOperationException>(() => Telemetry.ParseEndpoint(value));
        Assert.DoesNotContain(value, error.Message);
    }

    private sealed class JsonCapture : ILogEventSink
    {
        public ConcurrentQueue<string> Lines { get; } = new();

        public void Emit(LogEvent logEvent)
        {
            using var output = new StringWriter();
            new JsonFormatter(renderMessage: true).Format(logEvent, output);
            Lines.Enqueue(output.ToString());
        }
    }

    private sealed class ActivityCapture(ActivityTraceId traceId) : BaseProcessor<Activity>
    {
        public TaskCompletionSource<Activity> Completion { get; } = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public override void OnEnd(Activity data)
        {
            if (data.TraceId == traceId && data.Kind == ActivityKind.Server)
            {
                Completion.TrySetResult(data);
            }
        }
    }

    private sealed record Point(string Name, KeyValuePair<string, object?>[] Tags);

    private sealed class MetricCapture : BaseExporter<Metric>
    {
        public ConcurrentQueue<Point> Points { get; } = new();

        public override ExportResult Export(in Batch<Metric> batch)
        {
            foreach (var metric in batch)
            {
                foreach (ref readonly var point in metric.GetMetricPoints())
                {
                    var tags = new List<KeyValuePair<string, object?>>();
                    foreach (var tag in point.Tags)
                    {
                        tags.Add(tag);
                    }
                    Points.Enqueue(new Point(metric.Name, tags.ToArray()));
                }
            }
            return ExportResult.Success;
        }
    }

    private sealed class UnavailableCollector : HttpMessageHandler
    {
        public ConcurrentQueue<string> Attempts { get; } = new();

        protected override HttpResponseMessage Send(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Attempts.Enqueue(request.RequestUri!.AbsolutePath);
            return new HttpResponseMessage(HttpStatusCode.ServiceUnavailable);
        }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(Send(request, cancellationToken));
    }
}
