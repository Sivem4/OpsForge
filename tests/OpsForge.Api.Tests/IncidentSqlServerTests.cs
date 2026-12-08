using System.Net;
using System.Net.Http.Json;
using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using OpsForge.Api.Data;
using OpsForge.Api.Incidents;

namespace OpsForge.Api.Tests;

[Trait("Category", "SqlServer")]
public sealed class IncidentSqlServerTests(SqlServerFixture fixture) : IClassFixture<SqlServerFixture>
{
    private const string Incidents = "/api/incidents";

    [Fact]
    public async Task Crud_persists_across_hosts_and_lists_incidents_in_descending_id_order()
    {
        var token = TestContext.Current.CancellationToken;
        var database = await fixture.CreateDatabaseAsync(token);
        using var factory = new TestApiFactory(database);
        using var client = factory.CreateClient();
        var firstTitle = $"Integration test {Guid.NewGuid():N}";
        var secondTitle = $"Integration test {Guid.NewGuid():N}";

        using var created = await client.PostAsJsonAsync(Incidents,
            new { title = $"  {firstTitle}  ", description = "  Example details  ", status = "open" }, token);
        Assert.Equal(HttpStatusCode.Created, created.StatusCode);
        var first = await created.Content.ReadFromJsonAsync<IncidentResponse>(token);
        Assert.NotNull(first);
        Assert.NotNull(created.Headers.Location);
        Assert.Equal($"{Incidents}/{first.Id}", new Uri(client.BaseAddress!, created.Headers.Location).AbsolutePath);
        Assert.Equal(firstTitle, first.Title);
        Assert.Equal("Example details", first.Description);
        Assert.Equal("open", first.Status);
        Assert.Equal(first.CreatedAtUtc, first.UpdatedAtUtc);
        Assert.Equal(TimeSpan.Zero, first.CreatedAtUtc.Offset);
        Assert.Equal(first, await client.GetFromJsonAsync<IncidentResponse>(created.Headers.Location, token));

        using var secondCreated = await client.PostAsJsonAsync(Incidents,
            new { title = secondTitle, description = new string('x', 2000), status = "inProgress" }, token);
        Assert.Equal(HttpStatusCode.Created, secondCreated.StatusCode);
        var second = await secondCreated.Content.ReadFromJsonAsync<IncidentResponse>(token);
        Assert.NotNull(second);
        Assert.Equal("inProgress", second.Status);
        Assert.Equal(2000, second.Description?.Length);
        var incidents = await client.GetFromJsonAsync<IncidentResponse[]>(Incidents, token);
        Assert.NotNull(incidents);
        Assert.Equal(new[] { second.Id, first.Id }, incidents.Select(incident => incident.Id).ToArray());

        using var updated = await client.PutAsJsonAsync(created.Headers.Location,
            new { title = firstTitle, status = "resolved" }, token);
        Assert.Equal(HttpStatusCode.OK, updated.StatusCode);
        var saved = await updated.Content.ReadFromJsonAsync<IncidentResponse>(token);
        Assert.NotNull(saved);
        Assert.Equal("resolved", saved.Status);
        Assert.Null(saved.Description);
        Assert.Equal(first.CreatedAtUtc, saved.CreatedAtUtc);
        Assert.Equal(TimeSpan.Zero, saved.UpdatedAtUtc.Offset);
        Assert.True(saved.UpdatedAtUtc >= saved.CreatedAtUtc);

        using var restartedFactory = new TestApiFactory(database);
        using var restartedClient = restartedFactory.CreateClient();
        Assert.Equal(saved, await restartedClient.GetFromJsonAsync<IncidentResponse>(created.Headers.Location, token));

        using var deleted = await restartedClient.DeleteAsync(created.Headers.Location, token);
        Assert.Equal(HttpStatusCode.NoContent, deleted.StatusCode);
        Assert.Empty(await deleted.Content.ReadAsByteArrayAsync(token));

        using var missing = await restartedClient.GetAsync(created.Headers.Location, token);
        Assert.Equal(HttpStatusCode.NotFound, missing.StatusCode);
        Assert.Equal("application/problem+json", missing.Content.Headers.ContentType?.MediaType);

        using var missingUpdate = await restartedClient.PutAsJsonAsync(created.Headers.Location,
            new { title = firstTitle, status = "open" }, token);
        Assert.Equal(HttpStatusCode.NotFound, missingUpdate.StatusCode);
        using var repeatedDelete = await restartedClient.DeleteAsync(created.Headers.Location, token);
        Assert.Equal(HttpStatusCode.NotFound, repeatedDelete.StatusCode);
    }

    [Theory]
    [InlineData("CK_Incidents_Title_NotBlank", " ", (byte)1, 0, 0)]
    [InlineData("CK_Incidents_Status", null, (byte)4, 0, 0)]
    [InlineData("CK_Incidents_Timestamps_Utc", null, (byte)1, 1, 0)]
    [InlineData("CK_Incidents_Timestamps_Order", null, (byte)1, 0, -1)]
    public async Task Sql_server_enforces_check_constraints(
        string constraint, string? titleOverride, byte status, int offsetHours, int updatedOffsetSeconds)
    {
        var token = TestContext.Current.CancellationToken;
        var testDatabase = await fixture.CreateDatabaseAsync(token);
        using var factory = new TestApiFactory(testDatabase);
        await using var scope = factory.Services.CreateAsyncScope();
        var database = scope.ServiceProvider.GetRequiredService<OpsForgeDbContext>();
        await using var transaction = await database.Database.BeginTransactionAsync(token);
        var title = titleOverride ?? $"Constraint test {Guid.NewGuid():N}";
        var now = DateTimeOffset.UtcNow;
        var created = now.ToOffset(TimeSpan.FromHours(offsetHours));
        var updated = now.AddSeconds(updatedOffsetSeconds);

        var error = await Assert.ThrowsAsync<SqlException>(() => database.Database.ExecuteSqlInterpolatedAsync($"""
            INSERT INTO [Incidents] ([Title], [Status], [CreatedAtUtc], [UpdatedAtUtc])
            VALUES ({title}, {status}, {created}, {updated})
            """, token));

        Assert.Equal(547, error.Number);
        Assert.Contains(constraint, error.Message);
    }
}
