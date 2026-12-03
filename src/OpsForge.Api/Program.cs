using Microsoft.AspNetCore.Diagnostics.HealthChecks;
using Microsoft.AspNetCore.Mvc.ModelBinding.Metadata;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using OpsForge.Api.Data;
using OpsForge.Api.Operations;

var builder = WebApplication.CreateBuilder(args);

builder.Services.AddControllers(options =>
    options.ModelMetadataDetailsProviders.Add(new SystemTextJsonValidationMetadataProvider()));
builder.Services.AddProblemDetails();
builder.Services.AddSingleton(TimeProvider.System);
builder.Services.AddSingleton(ReleaseMetadata.Read(typeof(Program).Assembly));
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

app.UseExceptionHandler(error => error.Run(context => Results.Problem(
    statusCode: StatusCodes.Status500InternalServerError,
    title: "An unexpected error occurred.",
    extensions: new Dictionary<string, object?> { ["traceId"] = context.TraceIdentifier })
    .ExecuteAsync(context)));
app.UseStatusCodePages(status => Results.Problem(statusCode: status.HttpContext.Response.StatusCode)
    .ExecuteAsync(status.HttpContext));
app.MapHealthChecks("/health/live", HealthOptions(_ => false))
    .WithMetadata(new HttpMethodMetadata([HttpMethods.Get]));
app.MapHealthChecks("/health/ready", HealthOptions(check => check.Tags.Contains("ready")))
    .WithMetadata(new HttpMethodMetadata([HttpMethods.Get]));
app.MapControllers();

app.Run();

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
