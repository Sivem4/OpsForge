using OpsForge.Api.Incidents;

namespace OpsForge.Api.Tests;

public sealed class IncidentTests
{
    [Theory]
    [InlineData(IncidentStatus.Open, "open", 1)]
    [InlineData(IncidentStatus.InProgress, "inProgress", 2)]
    [InlineData(IncidentStatus.Resolved, "resolved", 3)]
    public void Status_has_stable_wire_and_database_representations(IncidentStatus status, string text, int databaseValue)
    {
        Assert.Equal(status, IncidentStatusText.Parse(text));
        Assert.Equal(text, IncidentStatusText.Format(status));
        Assert.Equal(databaseValue, (int)status);
    }

    [Theory]
    [InlineData(null, null)]
    [InlineData(" \t\n", null)]
    [InlineData("  SQL connectivity  ", "SQL connectivity")]
    public void Creation_normalizes_text_and_stores_utc_timestamps(string? description, string? expectedDescription)
    {
        var observedTime = new DateTimeOffset(2026, 11, 28, 18, 15, 0, TimeSpan.FromHours(1));
        var incident = new Incident("  Database timeout  ", description, IncidentStatus.Open, observedTime);

        Assert.Equal("Database timeout", incident.Title);
        Assert.Equal(expectedDescription, incident.Description);
        Assert.Equal(observedTime.ToUniversalTime(), incident.CreatedAtUtc);
        Assert.Equal(incident.CreatedAtUtc, incident.UpdatedAtUtc);
        Assert.Equal(TimeSpan.Zero, incident.CreatedAtUtc.Offset);
        Assert.Equal(TimeSpan.Zero, incident.UpdatedAtUtc.Offset);
    }

    [Fact]
    public void Updating_keeps_creation_time_and_does_not_move_update_time_backwards()
    {
        var created = new DateTimeOffset(2026, 11, 28, 17, 15, 0, TimeSpan.Zero);
        var later = created.AddMinutes(1);
        var incident = new Incident("Before", "Old details", IncidentStatus.Open, created);

        incident.Update("  Investigating  ", " ", IncidentStatus.InProgress, later.ToOffset(TimeSpan.FromHours(1)));

        Assert.Equal(created, incident.CreatedAtUtc);
        Assert.Equal(later, incident.UpdatedAtUtc);
        Assert.Equal(TimeSpan.Zero, incident.UpdatedAtUtc.Offset);
        Assert.Equal("Investigating", incident.Title);
        Assert.Null(incident.Description);

        incident.Update("Resolved", null, IncidentStatus.Resolved, created.AddSeconds(-1));

        Assert.Equal(created, incident.CreatedAtUtc);
        Assert.Equal(later, incident.UpdatedAtUtc);
        Assert.Equal(IncidentStatus.Resolved, incident.Status);
    }

    [Theory]
    [InlineData(@"Server=(localdb)\MSSQLLocalDB;Database=OpsForge_Dev;Integrated Security=True;Encrypt=True;TrustServerCertificate=True")]
    [InlineData(@"Server=sql.example.invalid;Database=OpsForge_Phase1Tests;Integrated Security=True;Encrypt=True;TrustServerCertificate=True")]
    [InlineData(@"Server=(localdb)\OtherInstance;Database=OpsForge_Phase1Tests;Integrated Security=True;Encrypt=True;TrustServerCertificate=True")]
    [InlineData(@"Server=(localdb)\MSSQLLocalDB;Database=OpsForge_Phase1Tests;Integrated Security=True;Encrypt=True;TrustServerCertificate=True;Failover Partner=sql.example.invalid")]
    [InlineData(@"Server=(localdb)\MSSQLLocalDB;Database=OpsForge_Phase1Tests;Integrated Security=True;Encrypt=True;TrustServerCertificate=True;AttachDbFilename=C:\example.mdf")]
    public void Sql_test_target_guard_rejects_unapproved_targets(string connectionString)
    {
        Assert.Throws<InvalidOperationException>(() => TestApiFactory.ValidateSqlServerTarget(connectionString));
    }

    [Fact]
    public void Sql_test_target_guard_accepts_the_documented_local_target()
    {
        const string connectionString = @"Server=(localdb)\MSSQLLocalDB;Database=OpsForge_Phase1Tests;Integrated Security=True;Encrypt=True;TrustServerCertificate=True";

        Assert.Equal(connectionString, TestApiFactory.ValidateSqlServerTarget(connectionString));
    }
}
