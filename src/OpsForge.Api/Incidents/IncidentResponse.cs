namespace OpsForge.Api.Incidents;

public sealed record IncidentResponse(
    int Id,
    string Title,
    string? Description,
    string Status,
    DateTimeOffset CreatedAtUtc,
    DateTimeOffset UpdatedAtUtc)
{
    internal static IncidentResponse From(Incident incident) => new(
        incident.Id,
        incident.Title,
        incident.Description,
        IncidentStatusText.Format(incident.Status),
        incident.CreatedAtUtc,
        incident.UpdatedAtUtc);
}
