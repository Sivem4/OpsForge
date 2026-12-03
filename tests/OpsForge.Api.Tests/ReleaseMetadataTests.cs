using System.Reflection;
using System.Text.Json;
using OpsForge.Api.Operations;

namespace OpsForge.Api.Tests;

public sealed class ReleaseMetadataTests
{
    [Fact]
    public void Metadata_without_optional_attributes_serializes_as_null()
    {
        var metadata = ReleaseMetadata.FromAttributes([new AssemblyMetadataAttribute("OpsForge.ReleaseVersion", "0.1.0")]);

        Assert.Equal("""{"version":"0.1.0","commitSha":null,"buildTimestampUtc":null}""",
            JsonSerializer.Serialize(metadata, JsonSerializerOptions.Web));
    }

    [Fact]
    public void Metadata_uses_explicit_opsforge_attributes()
    {
        const string sha = "0123456789abcdef0123456789abcdef01234567";
        const string timestamp = "2026-11-30T17:00:00Z";
        var metadata = ReleaseMetadata.FromAttributes(
        [
            new AssemblyMetadataAttribute("SourceRevisionId", "unrelated"),
            new AssemblyMetadataAttribute("OpsForge.ReleaseVersion", "0.1.0"),
            new AssemblyMetadataAttribute("OpsForge.CommitSha", sha),
            new AssemblyMetadataAttribute("OpsForge.BuildTimestampUtc", timestamp)
        ]);

        Assert.Equal(new ReleaseMetadata("0.1.0", sha, timestamp), metadata);
    }
}
