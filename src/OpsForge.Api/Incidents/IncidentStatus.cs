namespace OpsForge.Api.Incidents;

public enum IncidentStatus : byte
{
    Open = 1,
    InProgress = 2,
    Resolved = 3
}

internal static class IncidentStatusText
{
    public const string Open = "open";
    public const string InProgress = "inProgress";
    public const string Resolved = "resolved";

    public static IncidentStatus Parse(string value) => value switch
    {
        Open => IncidentStatus.Open,
        InProgress => IncidentStatus.InProgress,
        Resolved => IncidentStatus.Resolved,
        _ => throw new ArgumentOutOfRangeException(nameof(value), "Invalid incident status.")
    };

    public static string Format(IncidentStatus status) => status switch
    {
        IncidentStatus.Open => Open,
        IncidentStatus.InProgress => InProgress,
        IncidentStatus.Resolved => Resolved,
        _ => throw new ArgumentOutOfRangeException(nameof(status), "Invalid incident status.")
    };
}
