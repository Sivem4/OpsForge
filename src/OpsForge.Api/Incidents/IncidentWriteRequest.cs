using System.ComponentModel.DataAnnotations;

namespace OpsForge.Api.Incidents;

public sealed class IncidentWriteRequest
{
    [Required, StringLength(Incident.TitleMaxLength)]
    public string Title { get; init; } = null!;

    [StringLength(Incident.DescriptionMaxLength)]
    public string? Description { get; init; }

    [Required, AllowedValues(IncidentStatusText.Open, IncidentStatusText.InProgress, IncidentStatusText.Resolved)]
    public string Status { get; init; } = null!;
}
