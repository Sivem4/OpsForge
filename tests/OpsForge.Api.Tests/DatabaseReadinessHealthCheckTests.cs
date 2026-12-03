using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using Microsoft.Extensions.Options;
using OpsForge.Api.Operations;

namespace OpsForge.Api.Tests;

public sealed class DatabaseReadinessHealthCheckTests
{
    private static readonly TimeSpan TestLimit = TimeSpan.FromSeconds(12);

    [Fact]
    public async Task Successful_probe_releases_slot()
    {
        var probe = new Probe(_ => Task.FromResult(true));
        var check = CreateCheck(probe);

        Assert.Equal(HealthStatus.Healthy, await StatusAsync(check, TestContext.Current.CancellationToken));
        Assert.Equal(HealthStatus.Healthy, await StatusAsync(check, TestContext.Current.CancellationToken));
        Assert.Equal(2, probe.Calls);
    }

    [Fact]
    public async Task Faulted_probe_is_sanitized_and_releases_slot()
    {
        var probe = new Probe(_ => Task.FromException<bool>(new InvalidOperationException("private SQL diagnostic")));
        var check = CreateCheck(probe);
        var result = await check.CheckHealthAsync(new HealthCheckContext(), TestContext.Current.CancellationToken);
        Assert.Equal(HealthStatus.Unhealthy, result.Status);
        Assert.Null(result.Exception);
        Assert.Null(result.Description);
        Assert.Empty(result.Data);

        Assert.Equal(HealthStatus.Healthy, await StatusAsync(check, TestContext.Current.CancellationToken));
        Assert.Equal(2, probe.Calls);
    }

    [Fact]
    public async Task Already_canceled_request_starts_no_probe()
    {
        var probe = new Probe(_ => Task.FromResult(true));
        var check = CreateCheck(probe);
        using var request = new CancellationTokenSource();
        request.Cancel();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => StatusAsync(check, request.Token));
        Assert.Equal(0, probe.Calls);
    }

    [Fact]
    public async Task Cancellation_while_waiting_for_slot_starts_no_additional_probe()
    {
        var entered = NewSignal();
        var finish = NewSignal();
        var probe = new Probe(_ =>
        {
            entered.SetResult();
            return CompleteAsync(finish);
        });
        var check = CreateCheck(probe);
        var first = StatusAsync(check, TestContext.Current.CancellationToken);
        try
        {
            await WaitForAsync(entered);
            using var waitingRequest = new CancellationTokenSource();
            var waiting = StatusAsync(check, waitingRequest.Token);
            waitingRequest.Cancel();

            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => waiting);
            Assert.Equal(1, probe.Calls);
        }
        finally
        {
            finish.TrySetResult();
        }

        Assert.Equal(HealthStatus.Healthy, await first);
        Assert.Equal(HealthStatus.Healthy, await StatusAsync(check, TestContext.Current.CancellationToken));
    }

    [Fact]
    public async Task Cancellation_during_work_retains_slot_until_canceled_worker_finishes()
    {
        var entered = NewSignal();
        var workCanceled = NewSignal();
        var finish = NewSignal();
        var probe = new Probe(async token =>
        {
            using var registration = token.Register(() => workCanceled.TrySetResult());
            entered.SetResult();
            await finish.Task;
            token.ThrowIfCancellationRequested();
            return true;
        });
        var check = CreateCheck(probe);
        using var request = new CancellationTokenSource();
        var first = StatusAsync(check, request.Token);
        Task<HealthStatus> next;
        try
        {
            await WaitForAsync(entered);
            await request.CancelAsync();
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => first);
            await WaitForAsync(workCanceled);

            next = StatusAsync(check, TestContext.Current.CancellationToken);
            Assert.False(next.IsCompleted);
            Assert.Equal(1, probe.Calls);
        }
        finally
        {
            finish.TrySetResult();
        }

        Assert.Equal(HealthStatus.Healthy, await next);
        Assert.Equal(2, probe.Calls);
    }

    [Fact]
    public async Task Timeout_during_synchronous_work_retains_slot_until_late_completion()
    {
        var entered = NewSignal();
        var finish = NewSignal();
        var probe = new Probe(_ =>
        {
            entered.SetResult();
            finish.Task.GetAwaiter().GetResult();
            return Task.FromResult(true);
        });
        var check = CreateCheck(probe, timeoutSeconds: 1);
        var first = StatusAsync(check, TestContext.Current.CancellationToken);
        Task<HealthStatus> next;
        try
        {
            await WaitForAsync(entered);
            Assert.Equal(HealthStatus.Unhealthy, await first);

            next = StatusAsync(check, TestContext.Current.CancellationToken);
            Assert.False(next.IsCompleted);
            Assert.Equal(1, probe.Calls);
        }
        finally
        {
            finish.TrySetResult();
        }

        Assert.Equal(HealthStatus.Healthy, await next);
        Assert.Equal(2, probe.Calls);
    }

    [Fact]
    public async Task Gate_wait_uses_the_readiness_budget_and_cannot_enqueue_physical_work()
    {
        var entered = NewSignal();
        var finish = NewSignal();
        var probe = new Probe(_ =>
        {
            entered.SetResult();
            return CompleteAsync(finish);
        });
        var check = CreateCheck(probe, timeoutSeconds: 1);
        var first = StatusAsync(check, TestContext.Current.CancellationToken);
        try
        {
            await WaitForAsync(entered);
            Assert.Equal(HealthStatus.Unhealthy, await first);
            Assert.Equal(HealthStatus.Unhealthy, await StatusAsync(check, TestContext.Current.CancellationToken));
            Assert.Equal(1, probe.Calls);
        }
        finally
        {
            finish.TrySetResult();
        }

        Assert.Equal(HealthStatus.Healthy, await StatusAsync(check, TestContext.Current.CancellationToken));
        Assert.Equal(2, probe.Calls);
    }

    [Fact]
    public async Task A_slow_driver_cancellation_callback_does_not_extend_the_http_wait()
    {
        var callbackStarted = NewSignal();
        var finishCallback = NewSignal();
        var finishWork = NewSignal();
        var probe = new Probe(async token =>
        {
            using var registration = token.Register(() =>
            {
                callbackStarted.TrySetResult();
                finishCallback.Task.GetAwaiter().GetResult();
            });
            await finishWork.Task;
            return true;
        });
        var check = CreateCheck(probe, timeoutSeconds: 1);
        var first = StatusAsync(check, TestContext.Current.CancellationToken);
        try
        {
            await WaitForAsync(callbackStarted);
            Assert.Equal(HealthStatus.Unhealthy, await first);
            Assert.Equal(1, probe.Calls);
        }
        finally
        {
            finishCallback.TrySetResult();
            finishWork.TrySetResult();
        }

        Assert.Equal(HealthStatus.Healthy, await StatusAsync(check, TestContext.Current.CancellationToken));
    }

    [Fact]
    public async Task A_slow_driver_callback_does_not_block_request_cancellation()
    {
        var entered = NewSignal();
        var callbackStarted = NewSignal();
        var finishCallback = NewSignal();
        var finishWork = NewSignal();
        var probe = new Probe(async token =>
        {
            using var registration = token.Register(() =>
            {
                callbackStarted.TrySetResult();
                finishCallback.Task.GetAwaiter().GetResult();
            });
            entered.SetResult();
            await finishWork.Task;
            return false;
        });
        var check = CreateCheck(probe);
        using var request = new CancellationTokenSource();
        var first = StatusAsync(check, request.Token);
        Task<HealthStatus> next;
        try
        {
            await WaitForAsync(entered);
            // A test task signals cancellation so an unexpected synchronous callback cannot hang the test thread.
            await Task.Run(request.Cancel, TestContext.Current.CancellationToken)
                .WaitAsync(TimeSpan.FromSeconds(2), TestContext.Current.CancellationToken);
            await WaitForAsync(callbackStarted);
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => first);
            next = StatusAsync(check, TestContext.Current.CancellationToken);
            Assert.False(next.IsCompleted);
            Assert.Equal(1, probe.Calls);
        }
        finally
        {
            finishCallback.TrySetResult();
            finishWork.TrySetResult();
        }

        Assert.Equal(HealthStatus.Healthy, await next);
    }

    [Fact]
    public async Task A_success_observed_after_the_monotonic_deadline_is_unhealthy()
    {
        var clock = new AdjustableTimestampClock();
        var probe = new Probe(_ =>
        {
            clock.Advance(TimeSpan.FromSeconds(6));
            return Task.FromResult(true);
        });
        var check = CreateCheck(probe, clock: clock);

        Assert.Equal(HealthStatus.Unhealthy, await StatusAsync(check, TestContext.Current.CancellationToken));
        Assert.Equal(HealthStatus.Healthy, await StatusAsync(check, TestContext.Current.CancellationToken));
    }

    [Fact]
    public async Task Client_cancellation_wins_over_a_concurrent_success()
    {
        using var request = new CancellationTokenSource();
        var probe = new Probe(_ =>
        {
            request.Cancel();
            return Task.FromResult(true);
        });
        var check = CreateCheck(probe);

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => StatusAsync(check, request.Token));
        Assert.Equal(HealthStatus.Healthy, await StatusAsync(check, TestContext.Current.CancellationToken));
    }

    private static DatabaseReadinessHealthCheck CreateCheck(Probe probe, int timeoutSeconds = 5, TimeProvider? clock = null) =>
        new(new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?>
            { ["ConnectionStrings:OpsForge"] = "synthetic connection" }).Build(),
            Options.Create(new ReadinessOptions { ReadinessTimeoutSeconds = timeoutSeconds }),
            probe, clock ?? TimeProvider.System);

    private static async Task<HealthStatus> StatusAsync(DatabaseReadinessHealthCheck check, CancellationToken token)
    {
        var result = await check.CheckHealthAsync(new HealthCheckContext(), token)
            .WaitAsync(TestLimit, TestContext.Current.CancellationToken);
        return result.Status;
    }

    private static TaskCompletionSource NewSignal() => new(TaskCreationOptions.RunContinuationsAsynchronously);

    private static Task WaitForAsync(TaskCompletionSource signal) =>
        signal.Task.WaitAsync(TestLimit, TestContext.Current.CancellationToken);

    private static async Task<bool> CompleteAsync(TaskCompletionSource signal)
    {
        await signal.Task;
        return true;
    }

    private sealed class Probe(Func<CancellationToken, Task<bool>> first) : IDatabaseReadinessProbe
    {
        private int _calls;

        public int Calls => Volatile.Read(ref _calls);

        public Task<bool> CheckAsync(string connectionString, ReadinessDeadline deadline, CancellationToken cancellationToken) =>
            Interlocked.Increment(ref _calls) == 1 ? first(cancellationToken) : Task.FromResult(true);
    }

    private sealed class AdjustableTimestampClock : TimeProvider
    {
        private long _ticks;

        public override long TimestampFrequency => TimeSpan.TicksPerSecond;
        public override long GetTimestamp() => Interlocked.Read(ref _ticks);

        public void Advance(TimeSpan elapsed) => Interlocked.Add(ref _ticks, elapsed.Ticks);
    }
}
