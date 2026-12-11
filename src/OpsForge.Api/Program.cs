using System.Reflection;
using Microsoft.AspNetCore.Diagnostics;
using Microsoft.AspNetCore.Diagnostics.HealthChecks;
using Microsoft.AspNetCore.Mvc.ModelBinding.Metadata;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using Microsoft.Extensions.Options;
using OpsForge.Api.Data;
using OpsForge.Api.Operations;

var release = ReleaseMetadata.Read(typeof(Program).Assembly);
using var bootstrap = RequestDiagnostics.ConfigureJson(new Serilog.LoggerConfiguration(),
    Environment.GetEnvironmentVariable("DOTNET_ENVIRONMENT")
        ?? Environment.GetEnvironmentVariable("ASPNETCORE_ENVIRONMENT")
        ?? Environments.Production, release).CreateLogger();
bootstrap.Information("Application starting");
try
{
    RunApplication(args, release);
}
catch (Exception error) when (error is not HostAbortedException)
{
    // Keep exception messages out of process stderr. In-process hosts still need the startup exception.
    if (error is OptionsValidationException validation && validation.OptionsType == typeof(ReadinessOptions))
    {
        bootstrap.Fatal("Invalid readiness configuration ({ExceptionType}, {ConfigurationKey})",
            error.GetType().FullName, ReadinessOptions.TimeoutKey);
    }
    else
    {
        bootstrap.Fatal("Application stopped during startup or execution ({ExceptionType})", error.GetType().FullName);
    }
    if (Assembly.GetEntryAssembly() != typeof(Program).Assembly)
    {
        throw;
    }
    Environment.ExitCode = 1;
}

static void RunApplication(string[] args, ReleaseMetadata release)
{
    var builder = WebApplication.CreateBuilder(args);
    RequestDiagnostics.AddLogging(builder, release);
    Telemetry.AddTelemetry(builder, release);
    builder.Services.AddControllers(options =>
        options.ModelMetadataDetailsProviders.Add(new SystemTextJsonValidationMetadataProvider()));
    builder.Services.AddProblemDetails();
    builder.Services.AddSingleton(TimeProvider.System);
    builder.Services.AddSingleton(release);
    builder.Services.AddOptions<ReadinessOptions>()
        .Configure<IConfiguration>((options, configuration) => options.Configure(configuration))
        .Validate(options => options.ReadinessTimeoutSeconds is >= 1 and <= 10,
            "OpsForge:Health:ReadinessTimeoutSeconds must be an integer from 1 to 10.")
        .ValidateOnStart();
    builder.Services.AddSingleton<IDatabaseReadinessProbe, SqlDatabaseReadinessProbe>();
    builder.Services.AddSingleton<DatabaseReadinessHealthCheck>();
    builder.Services.AddHealthChecks().AddCheck<DatabaseReadinessHealthCheck>(
        "database", tags: ["ready"]);
    builder.Services.AddDbContext<OpsForgeDbContext>((services, options) =>
    {
        var configuration = services.GetRequiredService<IConfiguration>();
        var connectionString = configuration.GetConnectionString("OpsForge");
        if (string.IsNullOrWhiteSpace(connectionString))
        {
            throw new InvalidOperationException("Configure ConnectionStrings:OpsForge to use SQL Server.");
        }
        options.UseSqlServer(connectionString);
    });

    var app = builder.Build();
    var diagnostics = app.Services.GetRequiredService<RequestDiagnostics>();
    var startup = app.Services.GetRequiredService<ILogger<RequestDiagnostics>>();
    app.Lifetime.ApplicationStarted.Register(() => startup.LogInformation("Application started"));
    app.UseRouting();
    app.Use((HttpContext context, RequestDelegate next) => diagnostics.InvokeAsync(context, next));
    app.UseExceptionHandler(new ExceptionHandlerOptions
    {
        ExceptionHandler = diagnostics.WriteUnexpectedError,
        SuppressDiagnosticsCallback = _ => true
    });
    app.UseStatusCodePages(status => Results.Problem(statusCode: status.HttpContext.Response.StatusCode)
        .ExecuteAsync(status.HttpContext));
    app.MapHealthChecks("/health/live", HealthOptions(_ => false))
        .WithMetadata(new HttpMethodMetadata([HttpMethods.Get]));
    app.MapHealthChecks("/health/ready", HealthOptions(check => check.Tags.Contains("ready")))
        .WithMetadata(new HttpMethodMetadata([HttpMethods.Get]));
    app.MapControllers();

    app.Run();
}

static HealthCheckOptions HealthOptions(Func<HealthCheckRegistration, bool> predicate) => new()
{
    Predicate = predicate,
    AllowCachingResponses = false,
    ResultStatusCodes =
    {
        [HealthStatus.Healthy] = StatusCodes.Status200OK,
        [HealthStatus.Degraded] = StatusCodes.Status503ServiceUnavailable,
        [HealthStatus.Unhealthy] = StatusCodes.Status503ServiceUnavailable
    },
    ResponseWriter = (context, report) =>
    {
        context.Response.Headers.CacheControl = "no-store";
        return context.Response.WriteAsJsonAsync(
            new { status = report.Status == HealthStatus.Healthy ? "healthy" : "unhealthy" },
            context.RequestAborted);
    }
};

public partial class Program;
