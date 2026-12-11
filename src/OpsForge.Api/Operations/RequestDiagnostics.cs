using System.Diagnostics;
using System.Diagnostics.Metrics;
using Microsoft.AspNetCore.Diagnostics;
using Serilog;
using Serilog.Core;
using Serilog.Events;
using Serilog.Formatting.Json;

namespace OpsForge.Api.Operations;

internal sealed class RequestDiagnostics
{
    internal const string MeterName = "OpsForge.Api";
    internal const string ServiceName = "opsforge-api";
    internal const string ReadinessRoute = "/health/ready";
    internal const string LivenessRoute = "/health/live";
    internal const string UnmatchedRoute = "(unmatched)";
    private static readonly object RouteKey = new();

    private readonly ILogger<RequestDiagnostics> logger;
    private readonly Counter<long> readinessChecks;

    public RequestDiagnostics(ILogger<RequestDiagnostics> logger, IMeterFactory meterFactory)
    {
        this.logger = logger;
        readinessChecks = meterFactory.Create(MeterName).CreateCounter<long>("opsforge.readiness.checks");
    }

    public async Task InvokeAsync(HttpContext context, RequestDelegate next)
    {
        var route = Route(context);
        context.Items[RouteKey] = route;
        var started = Stopwatch.GetTimestamp();
        try
        {
            await next(context);
        }
        finally
        {
            var status = context.Response.StatusCode;
            if (route == ReadinessRoute && status is StatusCodes.Status200OK or StatusCodes.Status503ServiceUnavailable)
            {
                readinessChecks.Add(1, new KeyValuePair<string, object?>("outcome",
                    status == StatusCodes.Status200OK ? "healthy" : "unhealthy"));
            }

            var level = status >= 500 ? LogLevel.Warning
                : (route is ReadinessRoute or LivenessRoute) && status == 200 ? LogLevel.Debug
                : LogLevel.Information;
            logger.Log(level, "HTTP {Method} {Route} finished with {StatusCode} in {ElapsedMs} ms (request {RequestId})",
                Method(context.Request.Method), route, status, Stopwatch.GetElapsedTime(started).TotalMilliseconds,
                context.TraceIdentifier);
        }
    }

    public Task WriteUnexpectedError(HttpContext context)
    {
        var type = context.Features.Get<IExceptionHandlerFeature>()?.Error.GetType().Name ?? "Unknown";
        var problemTraceId = Activity.Current?.Id ?? context.TraceIdentifier;
        logger.LogError("Unhandled {ExceptionType} for request {RequestId} (problem {ProblemTraceId})",
            type, context.TraceIdentifier, problemTraceId);
        return Results.Problem(
            statusCode: StatusCodes.Status500InternalServerError,
            title: "An unexpected error occurred.",
            extensions: new Dictionary<string, object?> { ["traceId"] = problemTraceId })
            .ExecuteAsync(context);
    }

    internal static string Route(HttpContext context) => context.Items.TryGetValue(RouteKey, out var saved)
        && saved is string route ? route : context.GetEndpoint() is RouteEndpoint endpoint
        && endpoint.RoutePattern.RawText is { } template ? "/" + template.TrimStart('/') : UnmatchedRoute;

    internal static string Method(object? value) => value is string method && method is
        "GET" or "POST" or "PUT" or "DELETE" or "HEAD" or "OPTIONS" or "PATCH" or "CONNECT" or "TRACE"
        ? method : "_OTHER";

    internal static LoggerConfiguration ConfigureJson(LoggerConfiguration configuration, string environment,
        ReleaseMetadata release, LogEventLevel level = LogEventLevel.Information) =>
        configuration.MinimumLevel.Is(level)
            .Enrich.WithProperty("Service", ServiceName)
            .Enrich.WithProperty("Environment", environment)
            .Enrich.WithProperty("ReleaseVersion", release.Version)
            .Enrich.WithProperty("ReleaseCommit", release.CommitSha)
            .Enrich.WithProperty("ReleaseBuildTimestampUtc", release.BuildTimestampUtc)
            .Enrich.With<SafeFields>()
            .WriteTo.Console(new JsonFormatter(renderMessage: true));

    internal static void AddLogging(WebApplicationBuilder builder, ReleaseMetadata release)
    {
        builder.Services.AddSerilog((services, configuration) =>
        {
            var setting = services.GetRequiredService<IConfiguration>()["OpsForge:Observability:MinimumLogLevel"];
            var level = Enum.TryParse<LogEventLevel>(setting, ignoreCase: true, out var value) && Enum.IsDefined(value)
                ? value : LogEventLevel.Information;
            ConfigureJson(configuration, services.GetRequiredService<IHostEnvironment>().EnvironmentName, release, level)
                // EF Core, SqlClient and ASP.NET can include SQL, exception messages and raw paths.
                .Filter.ByIncludingOnly(static evt =>
                    evt.Properties.TryGetValue("SourceContext", out var category) &&
                    category is ScalarValue { Value: string name } && name == typeof(RequestDiagnostics).FullName);
        }, preserveStaticLogger: true);
        builder.Services.AddSingleton<RequestDiagnostics>();
    }

    private sealed class SafeFields : ILogEventEnricher
    {
        private static readonly HashSet<string> Allowed = new(StringComparer.Ordinal)
        {
            "SourceContext", "Service", "Environment", "ReleaseVersion", "ReleaseCommit", "ReleaseBuildTimestampUtc",
            "ExceptionType", "ConfigurationKey", "RequestId", "ProblemTraceId", "Method", "Route", "StatusCode", "ElapsedMs"
        };

        public void Enrich(LogEvent logEvent, ILogEventPropertyFactory propertyFactory)
        {
            // The ASP.NET logging scope can add RequestPath even to a safe application event.
            foreach (var name in logEvent.Properties.Keys.Where(name => !Allowed.Contains(name)).ToArray())
            {
                logEvent.RemovePropertyIfPresent(name);
            }
        }
    }
}
