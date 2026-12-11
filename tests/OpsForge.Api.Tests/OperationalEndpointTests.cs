using System.Diagnostics;
using System.Net;
using System.Reflection;
using System.Text.Json;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using Microsoft.Extensions.Options;
using OpsForge.Api.Operations;

namespace OpsForge.Api.Tests;

public sealed class OperationalEndpointTests
{
    [Fact]
    public async Task Liveness_returns_healthy_without_invoking_the_probe()
    {
        using var root = new TestApiFactory();
        var probe = new Probe(_ => throw new InvalidOperationException("The probe was invoked."));
        using var factory = Configure(root, probe);
        using var client = factory.CreateClient();

        await AssertHealthAsync(client, "/health/live", HttpStatusCode.OK, """{"status":"healthy"}""");
        Assert.Equal(0, probe.Calls);
    }

    [Theory]
    [InlineData(true, HttpStatusCode.OK, """{"status":"healthy"}""")]
    [InlineData(false, HttpStatusCode.ServiceUnavailable, """{"status":"unhealthy"}""")]
    public async Task Readiness_returns_only_the_public_status(
        bool available, HttpStatusCode status, string expectedBody)
    {
        using var root = new TestApiFactory();
        var probe = new Probe(_ => available
            ? Task.FromResult(true)
            : Task.FromException<bool>(new InvalidOperationException("private connection diagnostic")));
        using var factory = Configure(root, probe);
        using var client = factory.CreateClient();

        await AssertHealthAsync(client, "/health/ready", status, expectedBody);
        Assert.Equal(1, probe.Calls);
    }

    [Fact]
    public async Task Readiness_timeout_returns_safe_503_while_the_probe_is_still_active()
    {
        using var root = new TestApiFactory();
        const string privateDiagnostic = "private SQL timeout diagnostic";
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var deadlineReached = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var releaseWorker = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var workerFinished = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var probe = new Probe(async token =>
        {
            using var registration = token.Register(() => deadlineReached.TrySetResult());
            started.SetResult();
            try
            {
                // Hold the probe past cancellation to exercise the HTTP deadline independently of driver cleanup.
                await releaseWorker.Task;
                throw new InvalidOperationException(privateDiagnostic);
            }
            finally
            {
                workerFinished.TrySetResult();
            }
        });
        using var factory = Configure(root, probe, new Dictionary<string, string?>
            { [ReadinessOptions.TimeoutKey] = "1" });
        using var client = factory.CreateClient();
        using var watchdog = CancellationTokenSource.CreateLinkedTokenSource(TestContext.Current.CancellationToken);
        watchdog.CancelAfter(TimeSpan.FromSeconds(15));

        try
        {
            var request = client.GetAsync("/health/ready", watchdog.Token);
            await started.Task.WaitAsync(watchdog.Token);
            using var response = await request.WaitAsync(watchdog.Token);
            await deadlineReached.Task.WaitAsync(watchdog.Token);
            watchdog.Token.ThrowIfCancellationRequested();
            Assert.False(workerFinished.Task.IsCompleted);
            Assert.Equal(1, probe.Calls);
            Assert.Equal(HttpStatusCode.ServiceUnavailable, response.StatusCode);
            AssertJsonNoStore(response);
            var body = await response.Content.ReadAsStringAsync(watchdog.Token);
            Assert.Equal("""{"status":"unhealthy"}""", body);
            Assert.DoesNotContain(privateDiagnostic, body);
        }
        finally
        {
            releaseWorker.TrySetResult();
        }
    }

    [Fact]
    public async Task Missing_sql_configuration_is_unready_but_liveness_and_version_still_work()
    {
        using var root = new TestApiFactory();
        var probe = new Probe(_ => Task.FromResult(true));
        using var factory = Configure(root, probe, new Dictionary<string, string?>
            { ["ConnectionStrings:OpsForge"] = "" });
        using var client = factory.CreateClient();

        await AssertHealthAsync(client, "/health/live", HttpStatusCode.OK, """{"status":"healthy"}""");
        await AssertHealthAsync(client, "/health/ready", HttpStatusCode.ServiceUnavailable, """{"status":"unhealthy"}""");
        using var version = await client.GetAsync("/api/version", TestContext.Current.CancellationToken);
        Assert.Equal(HttpStatusCode.OK, version.StatusCode);
        Assert.Equal(0, probe.Calls);
    }

    [Fact]
    public async Task Request_cancellation_reaches_the_started_probe()
    {
        using var root = new TestApiFactory();
        var entered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var canceled = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var probe = new Probe(async token =>
        {
            using var registration = token.Register(() => canceled.TrySetResult());
            entered.SetResult();
            await canceled.Task;
            token.ThrowIfCancellationRequested();
            return true;
        });
        using var factory = Configure(root, probe, new Dictionary<string, string?>
            { [ReadinessOptions.TimeoutKey] = "10" });
        using var client = factory.CreateClient();
        using var requestCancellation = CancellationTokenSource.CreateLinkedTokenSource(
            TestContext.Current.CancellationToken);

        var response = client.GetAsync("/health/ready", requestCancellation.Token);
        try
        {
            await entered.Task.WaitAsync(TimeSpan.FromSeconds(5), TestContext.Current.CancellationToken);
            await requestCancellation.CancelAsync();
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => response);
            await canceled.Task.WaitAsync(TimeSpan.FromSeconds(5), TestContext.Current.CancellationToken);
        }
        finally
        {
            canceled.TrySetResult();
        }
    }

    [Fact]
    public void Readiness_health_registration_reuses_the_gate_across_service_scopes()
    {
        using var factory = new TestApiFactory();
        using var first = factory.Services.CreateScope();
        using var second = factory.Services.CreateScope();
        var registration = factory.Services
            .GetRequiredService<IOptions<HealthCheckServiceOptions>>()
            .Value.Registrations.Single(check => check.Tags.Contains("ready"));

        Assert.Same(registration.Factory(first.ServiceProvider), registration.Factory(second.ServiceProvider));
    }

    [Theory]
    [InlineData("/health/live")]
    [InlineData("/health/ready")]
    [InlineData("/api/version")]
    public async Task Operational_endpoints_reject_non_get_methods(string path)
    {
        using var root = new TestApiFactory();
        var probe = new Probe(_ => Task.FromResult(true));
        using var factory = Configure(root, probe);
        using var client = factory.CreateClient();
        HttpMethod[] methods =
            [HttpMethod.Post, HttpMethod.Put, HttpMethod.Patch, HttpMethod.Delete, HttpMethod.Options, HttpMethod.Head];
        foreach (var method in methods)
        {
            using var request = new HttpRequestMessage(method, path);
            using var response = await client.SendAsync(request, TestContext.Current.CancellationToken);
            Assert.Equal(HttpStatusCode.MethodNotAllowed, response.StatusCode);
        }

        Assert.Equal(0, probe.Calls);
    }

    [Theory]
    [InlineData(null, 3)]
    [InlineData("1", 1)]
    [InlineData("10", 10)]
    public void Valid_readiness_configuration_starts_the_host(string? value, int expected)
    {
        using var root = new TestApiFactory();
        using var factory = Configure(root, configuration: new Dictionary<string, string?>
            { [ReadinessOptions.TimeoutKey] = value });
        using var client = factory.CreateClient();

        var options = factory.Services.GetRequiredService<IOptions<ReadinessOptions>>();
        Assert.Equal(expected, options.Value.ReadinessTimeoutSeconds);
    }

    [Theory]
    [InlineData("0")]
    [InlineData("11")]
    [InlineData("private-invalid-value")]
    [InlineData("1.5")]
    public async Task Invalid_readiness_configuration_fails_startup_without_echoing_the_value(string value)
    {
        // DeferredHost can read the service provider after a failed startup has already disposed it.
        // Observe the actual entry point's failure without going through WebApplicationFactory.
        var startInfo = new ProcessStartInfo
        {
            FileName = Environment.GetEnvironmentVariable("DOTNET_HOST_PATH") ?? "dotnet",
            WorkingDirectory = AppContext.BaseDirectory,
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            ArgumentList = { typeof(Program).Assembly.Location, "--urls", "http://127.0.0.1:0" }
        };
        startInfo.Environment[ReadinessOptions.TimeoutKey.Replace(":", "__", StringComparison.Ordinal)] = value;

        using var watchdog = CancellationTokenSource.CreateLinkedTokenSource(TestContext.Current.CancellationToken);
        watchdog.CancelAfter(TimeSpan.FromSeconds(15));
        using var process = Process.Start(startInfo) ?? throw new InvalidOperationException("Could not start the API process.");
        var stdout = process.StandardOutput.ReadToEndAsync(watchdog.Token);
        var stderr = process.StandardError.ReadToEndAsync(watchdog.Token);
        try
        {
            await process.WaitForExitAsync(watchdog.Token);
        }
        finally
        {
            if (!process.HasExited)
            {
                process.Kill(entireProcessTree: true);
                using var cleanup = new CancellationTokenSource(TimeSpan.FromSeconds(5));
                await process.WaitForExitAsync(cleanup.Token);
            }
        }

        Assert.NotEqual(0, process.ExitCode);
        var standardOutput = await stdout;
        var output = standardOutput + (await stderr);
        var logs = standardOutput.Split('\n', StringSplitOptions.RemoveEmptyEntries)
            .Select(line => JsonSerializer.Deserialize<JsonElement>(line)).ToArray();
        var failure = Assert.Single(logs, entry => entry.GetProperty("Level").GetString() == "Fatal");
        var fields = failure.GetProperty("Properties");
        Assert.Equal(typeof(OptionsValidationException).FullName, fields.GetProperty("ExceptionType").GetString());
        Assert.Equal(ReadinessOptions.TimeoutKey, fields.GetProperty("ConfigurationKey").GetString());
        Assert.DoesNotContain(nameof(ObjectDisposedException), output);
        Assert.DoesNotContain("private-invalid-value", output);
    }

    [Fact]
    public async Task Version_contract_is_stable_and_runtime_configuration_does_not_change_it()
    {
        using var root = new TestApiFactory();
        using var factory = Configure(root, configuration: new Dictionary<string, string?>
        {
            ["OpsForgeCommitSha"] = "runtime-value",
            ["OpsForgeBuildTimestampUtc"] = "runtime-value",
            ["OpsForge:ReleaseVersion"] = "runtime-value"
        });
        using var client = factory.CreateClient();
        string? expectedCommitSha = null;
        string? expectedBuildTimestampUtc = null;
#if !DEBUG
        // Explicit metadata verification uses Release. Read the raw attributes independently of the endpoint.
        var attributes = typeof(Program).Assembly.GetCustomAttributes<AssemblyMetadataAttribute>().ToArray();
        expectedCommitSha = attributes.SingleOrDefault(attribute => attribute.Key == "OpsForge.CommitSha")?.Value;
        expectedBuildTimestampUtc = attributes.SingleOrDefault(attribute => attribute.Key == "OpsForge.BuildTimestampUtc")?.Value;
#endif
        using var first = await client.GetAsync("/api/version", TestContext.Current.CancellationToken);
        using var second = await client.GetAsync("/api/version", TestContext.Current.CancellationToken);
        Assert.Equal(HttpStatusCode.OK, first.StatusCode);
        Assert.Equal(HttpStatusCode.OK, second.StatusCode);
        AssertJsonNoStore(first);
        AssertJsonNoStore(second);

        var payload = await first.Content.ReadAsStringAsync(TestContext.Current.CancellationToken);
        Assert.Equal(payload, await second.Content.ReadAsStringAsync(TestContext.Current.CancellationToken));
        using var parsed = JsonDocument.Parse(payload);
        var json = parsed.RootElement;
        Assert.Equal(3, json.EnumerateObject().Count());
        Assert.Equal("0.1.0", json.GetProperty("version").GetString());
        Assert.Equal(expectedCommitSha, json.GetProperty("commitSha").GetString());
        Assert.Equal(expectedBuildTimestampUtc, json.GetProperty("buildTimestampUtc").GetString());
    }

    private static WebApplicationFactory<Program> Configure(TestApiFactory root, Probe? probe = null,
        Dictionary<string, string?>? configuration = null) => root.WithWebHostBuilder(builder =>
    {
        if (configuration is not null)
        {
            builder.ConfigureAppConfiguration((_, sources) => sources.AddInMemoryCollection(configuration));
        }

        if (probe is not null)
        {
            builder.ConfigureTestServices(services => services.AddSingleton<IDatabaseReadinessProbe>(probe));
        }
    });

    private static async Task AssertHealthAsync(
        HttpClient client, string path, HttpStatusCode status, string expectedBody)
    {
        using var response = await client.GetAsync(path, TestContext.Current.CancellationToken);
        Assert.Equal(status, response.StatusCode);
        AssertJsonNoStore(response);
        Assert.Equal(expectedBody, await response.Content.ReadAsStringAsync(TestContext.Current.CancellationToken));
    }

    private static void AssertJsonNoStore(HttpResponseMessage response)
    {
        Assert.Equal("application/json", response.Content.Headers.ContentType?.MediaType);
        Assert.Equal("utf-8", response.Content.Headers.ContentType?.CharSet);
        Assert.True(response.Headers.CacheControl?.NoStore);
    }

    private sealed class Probe(Func<CancellationToken, Task<bool>> run) : IDatabaseReadinessProbe
    {
        private int _calls;

        public int Calls => Volatile.Read(ref _calls);

        public Task<bool> CheckAsync(string connectionString, ReadinessDeadline deadline, CancellationToken cancellationToken)
        {
            Interlocked.Increment(ref _calls);
            return run(cancellationToken);
        }
    }
}
