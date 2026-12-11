using System.Diagnostics;
using System.Globalization;
using OpenTelemetry;
using OpenTelemetry.Exporter;
using OpenTelemetry.Metrics;
using OpenTelemetry.Resources;
using OpenTelemetry.Trace;

namespace OpsForge.Api.Operations;

internal static class Telemetry
{
    internal static void AddTelemetry(WebApplicationBuilder builder, ReleaseMetadata release)
    {
        var section = builder.Configuration.GetSection("OpsForge:Observability");
        var endpointSetting = section["OtlpEndpoint"];
        var endpoint = string.IsNullOrEmpty(endpointSetting) ? null : ParseEndpoint(endpointSetting);
        var rate = ParseSamplingRate(section["TraceSampleRate"]);
        var environment = builder.Environment.EnvironmentName;

        builder.Services.AddOpenTelemetry().ConfigureResource(resource =>
        {
            resource.AddService(RequestDiagnostics.ServiceName, serviceVersion: release.Version);
            resource.AddAttributes([new("deployment.environment.name", environment)]);
            if (release.CommitSha is { } commit)
            {
                resource.AddAttributes([new("opsforge.release.commit_sha", commit)]);
            }
            if (release.BuildTimestampUtc is { } timestamp)
            {
                resource.AddAttributes([new("opsforge.release.build_timestamp_utc", timestamp)]);
            }
        }).WithTracing(tracing =>
        {
            tracing.SetSampler(new ParentBasedSampler(new TraceIdRatioBasedSampler(rate)))
                .AddAspNetCoreInstrumentation(options =>
                {
                    options.RecordException = false;
                    options.Filter = context => context.Request.Path != RequestDiagnostics.LivenessRoute;
                    options.EnrichWithHttpResponse = (activity, response) =>
                        activity.SetTag("http.route", RequestDiagnostics.Route(response.HttpContext));
                })
                .AddSqlClientInstrumentation(options => options.RecordException = false)
                .AddProcessor(new SanitizeActivity());
            if (endpoint is not null)
            {
                tracing.AddOtlpExporter(options =>
                {
                    ConfigureExporter(options, new Uri(endpoint, "v1/traces"));
                    options.BatchExportProcessorOptions.MaxQueueSize = 512;
                    options.BatchExportProcessorOptions.MaxExportBatchSize = 128;
                    options.BatchExportProcessorOptions.ScheduledDelayMilliseconds = 2000;
                    options.BatchExportProcessorOptions.ExporterTimeoutMilliseconds = 2000;
                });
            }
        }).WithMetrics(metrics =>
        {
            metrics.AddMeter("Microsoft.AspNetCore.Hosting", "System.Runtime", RequestDiagnostics.MeterName)
                .AddSqlClientInstrumentation()
                .AddView("http.server.request.duration", new ExplicitBucketHistogramConfiguration
                {
                    Boundaries = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10],
                    TagKeys = ["http.request.method", "http.route", "http.response.status_code"],
                    CardinalityLimit = 200
                })
                .AddView("http.server.active_requests", new MetricStreamConfiguration
                {
                    TagKeys = ["http.request.method"], CardinalityLimit = 16
                })
                .AddView("db.client.operation.duration", new ExplicitBucketHistogramConfiguration
                {
                    Boundaries = [0.001, 0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10],
                    TagKeys = ["db.system.name"], CardinalityLimit = 4
                });
            if (endpoint is not null)
            {
                metrics.AddOtlpExporter((options, reader) =>
                {
                    ConfigureExporter(options, new Uri(endpoint, "v1/metrics"));
                    reader.PeriodicExportingMetricReaderOptions.ExportIntervalMilliseconds = 10000;
                    reader.PeriodicExportingMetricReaderOptions.ExportTimeoutMilliseconds = 2000;
                });
            }
        });
    }

    private static void ConfigureExporter(OtlpExporterOptions options, Uri endpoint)
    {
        options.Endpoint = endpoint;
        options.Protocol = OtlpExportProtocol.HttpProtobuf;
        options.TimeoutMilliseconds = 2000;
        options.Headers = string.Empty;
    }

    internal static Uri ParseEndpoint(string value)
    {
        if (!Uri.TryCreate(value, UriKind.Absolute, out var uri) || uri.Scheme is not ("http" or "https")
            || uri.UserInfo.Length != 0 || uri.Query.Length != 0 || uri.Fragment.Length != 0 || uri.AbsolutePath != "/")
        {
            throw new InvalidOperationException("OpsForge:Observability:OtlpEndpoint must be an HTTP(S) origin.");
        }
        return uri;
    }

    internal static double ParseSamplingRate(string? value) =>
        value is null ? 0.1
        : double.TryParse(value, NumberStyles.Float, CultureInfo.InvariantCulture, out var rate) && rate is >= 0 and <= 1
        ? rate
        : throw new InvalidOperationException("OpsForge:Observability:TraceSampleRate must be from 0 to 1.");
}

internal sealed class SanitizeActivity : BaseProcessor<Activity>
{
    public override void OnEnd(Activity activity)
    {
        // Keep only bounded, useful fields before the export processor sees the activity.
        foreach (var tag in activity.TagObjects.ToArray())
        {
            if (tag.Key is not ("http.route" or "http.request.method" or "http.response.status_code" or "db.system.name"))
            {
                activity.SetTag(tag.Key, null);
            }
        }
        activity.TraceStateString = null;
        activity.SetStatus(activity.Status);
        if (activity.Kind == ActivityKind.Server)
        {
            var method = RequestDiagnostics.Method(activity.GetTagItem("http.request.method"));
            var route = activity.GetTagItem("http.route") as string ?? RequestDiagnostics.UnmatchedRoute;
            activity.SetTag("http.request.method", method);
            activity.DisplayName = $"{method} {route}";
        }
        else
        {
            activity.DisplayName = "SQL command";
        }
    }
}
