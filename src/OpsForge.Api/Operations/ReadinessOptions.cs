using System.Globalization;

namespace OpsForge.Api.Operations;

internal sealed class ReadinessOptions
{
    internal const string TimeoutKey = "OpsForge:Health:ReadinessTimeoutSeconds";

    public int ReadinessTimeoutSeconds { get; set; } = 3;

    internal void Configure(IConfiguration configuration)
    {
        var value = configuration[TimeoutKey];
        if (value is not null)
        {
            // Validate the parsed result without echoing an invalid configuration value.
            ReadinessTimeoutSeconds = int.TryParse(value, NumberStyles.Integer, CultureInfo.InvariantCulture,
                out var seconds) ? seconds : 0;
        }
    }
}
