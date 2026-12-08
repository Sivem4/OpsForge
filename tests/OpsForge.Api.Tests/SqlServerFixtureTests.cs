namespace OpsForge.Api.Tests;

public sealed class SqlServerFixtureTests
{
    private const string ContainerConnection = "Server=127.0.0.1,54321;Database=master;User ID=sa;TrustServerCertificate=True";

    [Fact]
    public void Cases_get_distinct_database_names()
    {
        var first = SqlServerFixture.CreateDatabaseConnection(ContainerConnection);
        var second = SqlServerFixture.CreateDatabaseConnection(ContainerConnection);

        Assert.StartsWith("OpsForgeTests_", first.InitialCatalog);
        Assert.StartsWith("OpsForgeTests_", second.InitialCatalog);
        Assert.NotEqual(first.InitialCatalog, second.InitialCatalog);
    }

    [Fact]
    public void Database_connections_keep_the_container_endpoint_and_use_a_bounded_login()
    {
        var connection = SqlServerFixture.CreateDatabaseConnection(ContainerConnection);

        Assert.Equal("127.0.0.1,54321", connection.DataSource);
        Assert.Equal("sa", connection.UserID);
        Assert.True(connection.TrustServerCertificate);
        Assert.Equal(5, connection.ConnectTimeout);
        Assert.False(connection.Pooling);
    }
}
