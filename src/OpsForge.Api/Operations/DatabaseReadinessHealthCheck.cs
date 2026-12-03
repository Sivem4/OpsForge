using Microsoft.Extensions.Diagnostics.HealthChecks;
using Microsoft.Extensions.Options;

namespace OpsForge.Api.Operations;

internal sealed class DatabaseReadinessHealthCheck(
    IConfiguration configuration,
    IOptions<ReadinessOptions> options,
    IDatabaseReadinessProbe probe,
    TimeProvider clock) : IHealthCheck
{
    private readonly SemaphoreSlim _gate = new(1, 1);

    public async Task<HealthCheckResult> CheckHealthAsync(
        HealthCheckContext context, CancellationToken cancellationToken = default)
    {
        var deadline = new ReadinessDeadline(clock, TimeSpan.FromSeconds(options.Value.ReadinessTimeoutSeconds));
        cancellationToken.ThrowIfCancellationRequested();
        var connectionString = configuration.GetConnectionString("OpsForge");
        if (string.IsNullOrWhiteSpace(connectionString))
        {
            cancellationToken.ThrowIfCancellationRequested();
            return HealthCheckResult.Unhealthy();
        }

        var ownsSlot = false;
        try
        {
            var remaining = deadline.Remaining;
            if (remaining <= TimeSpan.Zero)
            {
                cancellationToken.ThrowIfCancellationRequested();
                return HealthCheckResult.Unhealthy();
            }

            using (var slotTimeout = new CancellationTokenSource(remaining, clock))
            using (var slotCancellation = CancellationTokenSource.CreateLinkedTokenSource(
                       cancellationToken, slotTimeout.Token))
            {
                await _gate.WaitAsync(slotCancellation.Token);
                ownsSlot = true;
            }

            cancellationToken.ThrowIfCancellationRequested();
            if (deadline.Remaining <= TimeSpan.Zero)
            {
                return HealthCheckResult.Unhealthy();
            }

            // Schedule separately so synchronous driver work cannot block the HTTP wait.
            var worker = Task.Run(() => ProbeAndReleaseAsync(connectionString, deadline, cancellationToken));
            ownsSlot = false;
            _ = worker.ContinueWith(static task => { _ = task.Exception; }, CancellationToken.None,
                TaskContinuationOptions.OnlyOnFaulted | TaskContinuationOptions.ExecuteSynchronously,
                TaskScheduler.Default);

            remaining = deadline.Remaining;
            cancellationToken.ThrowIfCancellationRequested();
            if (remaining <= TimeSpan.Zero)
            {
                return HealthCheckResult.Unhealthy();
            }

            var available = await worker.WaitAsync(remaining, clock, cancellationToken);
            cancellationToken.ThrowIfCancellationRequested();
            return available && deadline.Remaining > TimeSpan.Zero
                ? HealthCheckResult.Healthy()
                : HealthCheckResult.Unhealthy();
        }
        catch (Exception error) when (error is TimeoutException or OperationCanceledException or TaskSchedulerException)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return HealthCheckResult.Unhealthy();
        }
        finally
        {
            if (ownsSlot)
            {
                _gate.Release();
            }
        }
    }

    private async Task<bool> ProbeAndReleaseAsync(
        string connectionString, ReadinessDeadline deadline, CancellationToken requestCancellation)
    {
        try
        {
            var remaining = deadline.Remaining;
            if (requestCancellation.IsCancellationRequested || remaining <= TimeSpan.Zero)
            {
                return false;
            }

            // The worker owns these sources until the probe and all driver callbacks finish.
            using var timeout = new CancellationTokenSource(remaining, clock);
            using var workCancellation = new CancellationTokenSource();
            Task? cancellationCallbacks = null;

            void CancelWork()
            {
                lock (workCancellation)
                {
                    // Signal the token synchronously and run driver callbacks off the signaling thread.
                    cancellationCallbacks ??= workCancellation.CancelAsync();
                }
            }

            try
            {
                using var requestRegistration = requestCancellation.Register(CancelWork);
                using var timeoutRegistration = timeout.Token.Register(CancelWork);
                if (requestCancellation.IsCancellationRequested || workCancellation.IsCancellationRequested ||
                    deadline.Remaining <= TimeSpan.Zero)
                {
                    return false;
                }

                return await probe.CheckAsync(connectionString, deadline, workCancellation.Token);
            }
            finally
            {
                // Both signal registrations have been disposed before reading the callback task.
                if (cancellationCallbacks is not null)
                {
                    await cancellationCallbacks;
                }
            }
        }
        catch (Exception)
        {
            // Keep driver diagnostics out of health check reports, including late completions.
            return false;
        }
        finally
        {
            _gate.Release();
        }
    }
}

internal readonly struct ReadinessDeadline(TimeProvider clock, TimeSpan budget)
{
    private readonly long _started = clock.GetTimestamp();

    public TimeSpan Remaining => budget - clock.GetElapsedTime(_started);
}
