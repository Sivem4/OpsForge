using Microsoft.Data.SqlClient;

namespace OpsForge.Api.Operations;

internal interface IDatabaseReadinessProbe
{
    Task<bool> CheckAsync(string connectionString, ReadinessDeadline deadline, CancellationToken cancellationToken);
}

internal sealed class SqlDatabaseReadinessProbe : IDatabaseReadinessProbe
{
    public async Task<bool> CheckAsync(
        string connectionString, ReadinessDeadline deadline, CancellationToken cancellationToken)
    {
        var settings = new SqlConnectionStringBuilder(connectionString)
        {
            Pooling = false,
            ConnectRetryCount = 0
        };
        var remaining = deadline.Remaining;
        cancellationToken.ThrowIfCancellationRequested();
        if (remaining <= TimeSpan.Zero)
        {
            return false;
        }

        settings.ConnectTimeout = TimeoutSeconds(remaining);
        await using var connection = new SqlConnection(settings.ConnectionString);
        cancellationToken.ThrowIfCancellationRequested();
        if (deadline.Remaining <= TimeSpan.Zero)
        {
            return false;
        }

        await connection.OpenAsync(cancellationToken);

        using var command = connection.CreateCommand();
        command.CommandText = "SELECT 1";
        remaining = deadline.Remaining;
        cancellationToken.ThrowIfCancellationRequested();
        if (remaining <= TimeSpan.Zero)
        {
            return false;
        }

        command.CommandTimeout = TimeoutSeconds(remaining);
        var scalar = await command.ExecuteScalarAsync(cancellationToken);
        return scalar is 1;
    }

    private static int TimeoutSeconds(TimeSpan remaining) => (int)Math.Ceiling(remaining.TotalSeconds);
}
