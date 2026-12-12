using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using OpsForge.Api.Data;

namespace OpsForge.Api.Incidents;

[ApiController]
[Route("api/incidents")]
public sealed class IncidentsController(OpsForgeDbContext database, TimeProvider clock) : ControllerBase
{
    [HttpGet]
    public async Task<ActionResult<IncidentResponse[]>> GetAll(CancellationToken cancellationToken)
    {
        var incidents = await database.Incidents.AsNoTracking()
            .OrderByDescending(incident => incident.Id)
            .ToListAsync(cancellationToken);

        return incidents.Select(IncidentResponse.From).ToArray();
    }

    [HttpGet("{id:int:min(1)}")]
    public async Task<ActionResult<IncidentResponse>> GetById(int id, CancellationToken cancellationToken)
    {
        var incident = await database.Incidents.AsNoTracking()
            .SingleOrDefaultAsync(incident => incident.Id == id, cancellationToken);

        return incident is null ? NotFound() : IncidentResponse.From(incident);
    }

    [HttpPost]
    public async Task<ActionResult<IncidentResponse>> Create(
        IncidentWriteRequest request,
        CancellationToken cancellationToken)
    {
        var incident = new Incident(request.Title, request.Description,
            IncidentStatusText.Parse(request.Status), clock.GetUtcNow());

        database.Incidents.Add(incident);
        await database.SaveChangesAsync(cancellationToken);

        // The proxy's internal host and scheme can differ from the caller's origin.
        var location = Url.Action(nameof(GetById), new { id = incident.Id })
            ?? throw new InvalidOperationException("Cannot generate the incident path.");
        return Created(location, IncidentResponse.From(incident));
    }

    [HttpPut("{id:int:min(1)}")]
    public async Task<ActionResult<IncidentResponse>> Update(
        int id,
        IncidentWriteRequest request,
        CancellationToken cancellationToken)
    {
        var incident = await database.Incidents.SingleOrDefaultAsync(
            incident => incident.Id == id, cancellationToken);
        if (incident is null)
        {
            return NotFound();
        }

        incident.Update(request.Title, request.Description, IncidentStatusText.Parse(request.Status), clock.GetUtcNow());
        // Write all editable fields even if they match the snapshot read by this request.
        database.Entry(incident).State = EntityState.Modified;
        database.Entry(incident).Property(value => value.CreatedAtUtc).IsModified = false;

        try
        {
            await database.SaveChangesAsync(cancellationToken);
        }
        catch (DbUpdateConcurrencyException)
        {
            // There is no concurrency token. A zero-row update means the row was deleted.
            return NotFound();
        }

        return IncidentResponse.From(incident);
    }

    [HttpDelete("{id:int:min(1)}")]
    public async Task<IActionResult> Delete(int id, CancellationToken cancellationToken)
    {
        var deleted = await database.Incidents.Where(incident => incident.Id == id)
            .ExecuteDeleteAsync(cancellationToken);

        return deleted == 0 ? NotFound() : NoContent();
    }
}
