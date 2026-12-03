using System.Data.Common;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Diagnostics;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using OpsForge.Api.Data;
using OpsForge.Api.Operations;

namespace OpsForge.Api.Tests;

internal sealed class TestApiFactory(string? sqlServerConnectionString = null) : WebApplicationFactory<Program>
{
    internal const string SqlServerVariable = "OPSFORGE_TEST_SQLSERVER";
    private const string ApprovedSqlServerConnection =
        @"Server=(localdb)\MSSQLLocalDB;Database=OpsForge_Phase1Tests;Integrated Security=True;Encrypt=True;TrustServerCertificate=True";

    private readonly string? _sqlServerConnectionString = sqlServerConnectionString is null
        ? null
        : ValidateSqlServerTarget(sqlServerConnectionString);

    internal static string ValidateSqlServerTarget(string connectionString)
    {
        const string message = "Use the documented LocalDB connection for OpsForge_Phase1Tests.";

        SqlConnectionStringBuilder requested;
        try
        {
            requested = new SqlConnectionStringBuilder(connectionString);
        }
        catch (ArgumentException)
        {
            throw new InvalidOperationException(message);
        }

        var approved = new SqlConnectionStringBuilder(ApprovedSqlServerConnection);
        if (!requested.EquivalentTo(approved))
        {
            throw new InvalidOperationException(message);
        }

        return ApprovedSqlServerConnection;
    }

    protected override void ConfigureWebHost(IWebHostBuilder builder)
    {
        builder.UseEnvironment("Development");
        builder.ConfigureAppConfiguration((_, configuration) =>
            configuration.AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["ConnectionStrings:OpsForge"] = _sqlServerConnectionString ??
                    "Server=127.0.0.1,1;Database=SqlConnectionsDisabled;Integrated Security=True"
            }));

        if (_sqlServerConnectionString is null)
        {
            builder.ConfigureTestServices(services =>
            {
                services.ConfigureDbContext<OpsForgeDbContext>(
                    options => options.AddInterceptors(new RejectSqlConnections()));
                services.AddSingleton<IDatabaseReadinessProbe, RejectReadinessProbe>();
            });
        }
    }

    private sealed class RejectReadinessProbe : IDatabaseReadinessProbe
    {
        public Task<bool> CheckAsync(
            string connectionString, ReadinessDeadline deadline, CancellationToken cancellationToken) =>
            throw new InvalidOperationException("SQL readiness connections are disabled in database-independent tests.");
    }

    private sealed class RejectSqlConnections : DbConnectionInterceptor
    {
        public override InterceptionResult ConnectionOpening(
            DbConnection connection, ConnectionEventData eventData, InterceptionResult result) =>
            throw new InvalidOperationException("SQL connections are disabled in database-independent tests.");

        public override ValueTask<InterceptionResult> ConnectionOpeningAsync(
            DbConnection connection,
            ConnectionEventData eventData,
            InterceptionResult result,
            CancellationToken cancellationToken = default) =>
            throw new InvalidOperationException("SQL connections are disabled in database-independent tests.");
    }
}
