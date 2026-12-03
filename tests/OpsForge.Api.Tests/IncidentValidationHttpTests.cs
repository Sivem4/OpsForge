using System.Net;
using System.Net.Http.Json;
using System.Text;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.TestHost;
using Microsoft.Extensions.DependencyInjection;

namespace OpsForge.Api.Tests;

public sealed class IncidentValidationHttpTests
{
    [Theory]
    [InlineData("""{"status":"open"}""", "title")]
    [InlineData("""{"title":"  \t","status":"open"}""", "title")]
    [InlineData("""{"title":"Incident"}""", "status")]
    [InlineData("""{"title":"Incident","status":null}""", "status")]
    [InlineData("""{"title":"Incident","status":"unsupported"}""", "status")]
    [InlineData("""{"title":"Incident","status":"Open"}""", "status")]
    [InlineData("""{"title":"Incident","status":"inprogress"}""", "status")]
    [InlineData("""{"title":"Incident","status":"open "}""", "status")]
    [InlineData("""{"title":"Incident","status":"1"}""", "status")]
    [InlineData("""{"title":"Incident","status":1}""", "$.status")]
    [InlineData("{", "$")]
    public async Task Post_rejects_invalid_json_or_fields_as_validation_problem(string json, string errorKey)
    {
        using var factory = new TestApiFactory();
        using var client = factory.CreateClient();
        using var content = new StringContent(json, Encoding.UTF8, "application/json");
        using var response = await client.PostAsync("/api/incidents", content, TestContext.Current.CancellationToken);

        await AssertValidationProblem(response, errorKey);
    }

    [Fact]
    public async Task Post_validates_title_length_before_trimming()
    {
        using var factory = new TestApiFactory();
        using var client = factory.CreateClient();
        using var response = await client.PostAsJsonAsync("/api/incidents",
            new { title = new string('x', 120) + " ", status = "open" }, TestContext.Current.CancellationToken);

        await AssertValidationProblem(response, "title");
    }

    [Fact]
    public async Task Put_validates_description_length_before_trimming()
    {
        using var factory = new TestApiFactory();
        using var client = factory.CreateClient();
        using var response = await client.PutAsJsonAsync("/api/incidents/1",
            new { title = "Incident", description = new string('x', 2000) + " ", status = "inProgress" },
            TestContext.Current.CancellationToken);

        await AssertValidationProblem(response, "description");
    }

    [Fact]
    public async Task Post_rejects_unsupported_media_type()
    {
        using var factory = new TestApiFactory();
        using var client = factory.CreateClient();
        using var content = new StringContent("text", Encoding.UTF8, "text/plain");
        using var response = await client.PostAsync("/api/incidents", content, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.UnsupportedMediaType, response.StatusCode);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);
    }

    [Theory]
    [InlineData("0")]
    [InlineData("-1")]
    [InlineData("not-a-number")]
    [InlineData("2147483648")]
    public async Task Get_rejects_invalid_route_ids(string id)
    {
        using var factory = new TestApiFactory();
        using var client = factory.CreateClient();
        using var response = await client.GetAsync($"/api/incidents/{id}", TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.NotFound, response.StatusCode);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);
    }

    [Theory]
    [InlineData("application/json")]
    [InlineData("text/plain")]
    public async Task Development_returns_generic_problem_details_for_unexpected_errors(string accept)
    {
        using var factory = new TestApiFactory();
        using var failingFactory = factory.WithWebHostBuilder(builder => builder.ConfigureTestServices(services =>
            services.AddSingleton<TimeProvider>(new FailingTimeProvider())));
        using var client = failingFactory.CreateClient();
        client.DefaultRequestHeaders.Accept.ParseAdd(accept);
        using var response = await client.PostAsJsonAsync("/api/incidents",
            new { title = "Incident", status = "open" }, TestContext.Current.CancellationToken);

        Assert.Equal(HttpStatusCode.InternalServerError, response.StatusCode);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);
        var problem = await response.Content.ReadFromJsonAsync<ProblemDetails>(TestContext.Current.CancellationToken);
        Assert.NotNull(problem);
        Assert.Equal(500, problem.Status);
        Assert.Equal("An unexpected error occurred.", problem.Title);
        Assert.Null(problem.Detail);
        Assert.True(problem.Extensions.ContainsKey("traceId"));
    }

    private static async Task AssertValidationProblem(HttpResponseMessage response, string errorKey)
    {
        Assert.Equal(HttpStatusCode.BadRequest, response.StatusCode);
        Assert.Equal("application/problem+json", response.Content.Headers.ContentType?.MediaType);

        var problem = await response.Content.ReadFromJsonAsync<ValidationProblemDetails>(TestContext.Current.CancellationToken);
        Assert.NotNull(problem);
        Assert.Equal(400, problem.Status);
        Assert.Contains(errorKey, problem.Errors.Keys);
    }

    private sealed class FailingTimeProvider : TimeProvider
    {
        public override DateTimeOffset GetUtcNow() => throw new InvalidOperationException("Private test marker.");
    }
}
