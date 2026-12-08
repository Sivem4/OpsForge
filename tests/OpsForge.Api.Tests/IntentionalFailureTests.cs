using Xunit;

namespace OpsForge.Api.Tests;

public sealed class IntentionalFailureTests
{
    [Fact]
    public void Pipeline_must_reject_failing_tests()
    {
        Assert.True(false, "Intentional CI failure");
    }
}