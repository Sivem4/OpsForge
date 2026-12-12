using System.Net;
using System.Net.Http.Json;
using Microsoft.AspNetCore.TestHost;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Diagnostics;
using Microsoft.Extensions.DependencyInjection;
using OpsForge.Api.Data;
using OpsForge.Api.Incidents;

namespace OpsForge.Api.Tests;

public sealed class IncidentLocationTests
{
    [Theory]
    [InlineData("http://opsforge-api", "https://web.example")]
    [InlineData("http://127.0.0.1:8080", "http://127.0.0.1:8080")]
    public async Task Post_returns_a_location_on_the_callers_origin(string upstream, string origin)
    {
        using var factory = new TestApiFactory();
        using var host = factory.WithWebHostBuilder(builder => builder.ConfigureTestServices(services =>
            services.ConfigureDbContext<OpsForgeDbContext>(options => options.AddInterceptors(new AssignIncidentId()))));
        using var client = host.CreateClient();
        client.DefaultRequestHeaders.Add("X-Forwarded-Host", "untrusted.invalid");
        client.DefaultRequestHeaders.Add("X-Forwarded-Proto", "https");

        using var response = await client.PostAsJsonAsync($"{upstream}/api/incidents",
            new { title = "Location check", status = "open" }, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.Created, response.StatusCode);
        var location = Assert.Single(response.Headers.GetValues("Location"));
        Assert.Equal("/api/incidents/42", location);
        Assert.Equal($"{origin}/api/incidents/42", new Uri(new Uri(origin), location).AbsoluteUri);
    }

    // Exercise MVC response formatting without SQL. IncidentSqlServerTests follows the URI against real data.
    private sealed class AssignIncidentId : SaveChangesInterceptor
    {
        public override ValueTask<InterceptionResult<int>> SavingChangesAsync(
            DbContextEventData eventData, InterceptionResult<int> result, CancellationToken cancellationToken = default)
        {
            var entry = eventData.Context!.ChangeTracker.Entries<Incident>().Single();
            entry.Property(incident => incident.Id).CurrentValue = 42;
            return ValueTask.FromResult(InterceptionResult<int>.SuppressWithResult(1));
        }
    }
}
