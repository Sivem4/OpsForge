using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;
using OpsForge.Api.Data;
using Testcontainers.MsSql;

namespace OpsForge.Api.Tests;

public sealed class SqlServerFixture : IAsyncLifetime
{
    private const string Image = "mcr.microsoft.com/mssql/server:2022-CU27-GDR2-ubuntu-22.04@sha256:11927f5edc5122658e90b3a80ee36e8aef779310bf771415c1d89271859c73fd";

    private readonly MsSqlContainer _container = new MsSqlBuilder(Image)
        .WithPassword($"Aa9-{Guid.NewGuid():N}")
        .Build();

    public async ValueTask InitializeAsync()
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(TestContext.Current.CancellationToken);
        timeout.CancelAfter(TimeSpan.FromMinutes(3));
        await _container.StartAsync(timeout.Token);
    }

    public ValueTask DisposeAsync() => _container.DisposeAsync();

    internal Task<Database> CreateDatabaseAsync(CancellationToken cancellationToken) =>
        Database.CreateAsync(_container, cancellationToken);

    internal static SqlConnectionStringBuilder CreateDatabaseConnection(string containerConnectionString) =>
        new(containerConnectionString)
        {
            InitialCatalog = $"OpsForgeTests_{Guid.NewGuid():N}",
            ConnectTimeout = 5,
            Pooling = false
        };

    internal sealed class Database
    {
        private Database(string connectionString) => ConnectionString = connectionString;

        internal string ConnectionString { get; }

        internal static async Task<Database> CreateAsync(MsSqlContainer container, CancellationToken cancellationToken)
        {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeout.CancelAfter(TimeSpan.FromSeconds(45));
            var connectionString = CreateDatabaseConnection(container.GetConnectionString()).ConnectionString;
            var options = new DbContextOptionsBuilder<OpsForgeDbContext>()
                .UseSqlServer(connectionString, sql => sql.CommandTimeout(15))
                .Options;

            await using var context = new OpsForgeDbContext(options);
            await context.Database.MigrateAsync(timeout.Token);
            return new Database(connectionString);
        }
    }
}
