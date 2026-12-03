using Microsoft.AspNetCore.Mvc;

namespace OpsForge.Api.Operations;

[ApiController]
[Route("api/version")]
public sealed class VersionController(ReleaseMetadata metadata) : ControllerBase
{
    [HttpGet]
    [Produces("application/json")]
    public IActionResult Get()
    {
        Response.Headers.CacheControl = "no-store";
        return new JsonResult(metadata);
    }
}
