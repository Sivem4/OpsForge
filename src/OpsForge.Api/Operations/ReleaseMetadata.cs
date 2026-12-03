using System.Reflection;

namespace OpsForge.Api.Operations;

public sealed record ReleaseMetadata(string Version, string? CommitSha, string? BuildTimestampUtc)
{
    internal static ReleaseMetadata Read(Assembly assembly) =>
        FromAttributes(assembly.GetCustomAttributes<AssemblyMetadataAttribute>());

    internal static ReleaseMetadata FromAttributes(IEnumerable<AssemblyMetadataAttribute> attributes)
    {
        var metadata = attributes.Where(attribute => attribute.Key.StartsWith("OpsForge.", StringComparison.Ordinal))
            .ToDictionary(attribute => attribute.Key, attribute => attribute.Value, StringComparer.Ordinal);

        return new ReleaseMetadata(
            metadata.GetValueOrDefault("OpsForge.ReleaseVersion")
                ?? throw new InvalidOperationException("The OpsForge release version is missing from the assembly."),
            metadata.GetValueOrDefault("OpsForge.CommitSha"),
            metadata.GetValueOrDefault("OpsForge.BuildTimestampUtc"));
    }
}
