namespace OpsForge.Api.Incidents;

public sealed class Incident
{
    internal const int TitleMaxLength = 120;
    internal const int DescriptionMaxLength = 2000;

    private Incident()
    {
    }

    internal Incident(string title, string? description, IncidentStatus status, DateTimeOffset timestamp)
    {
        CreatedAtUtc = timestamp.ToUniversalTime();
        UpdatedAtUtc = CreatedAtUtc;
        Update(title, description, status, timestamp);
    }

    public int Id { get; private set; }
    public string Title { get; private set; } = null!;
    public string? Description { get; private set; }
    public IncidentStatus Status { get; private set; }
    public DateTimeOffset CreatedAtUtc { get; private set; }
    public DateTimeOffset UpdatedAtUtc { get; private set; }

    internal void Update(string title, string? description, IncidentStatus status, DateTimeOffset timestamp)
    {
        Title = title.Trim();
        Description = string.IsNullOrWhiteSpace(description) ? null : description.Trim();
        Status = status;

        var utc = timestamp.ToUniversalTime();
        if (utc > UpdatedAtUtc)
        {
            UpdatedAtUtc = utc;
        }
    }
}
