import { describe, expect, it, vi } from "vitest";
import { deferred, jsonResponse, mockFetch, problemResponse } from "../test/setup";
import { createIncident, deleteIncident, getApiVersion, getIncidents, getLiveness, getReadiness } from "./opsforge";

const version = { version: "0.1.0", commitSha: null, buildTimestampUtc: null };
const draft = { title: "Queue delay", description: null, status: "open" } as const;

describe("OpsForge HTTP client", () => {
  it("parses a successful JSON response with a relative request path", async () => {
    const mock = mockFetch(({ path }) => path === "/api/version" ? jsonResponse(version) : undefined);
    await expect(getApiVersion(new AbortController().signal)).resolves.toEqual(version);
    expect(mock).toHaveBeenCalledWith("/api/version", expect.objectContaining({ method: "GET", cache: "no-store" }));
  });

  it("accepts DELETE 204 without trying to read the body", async () => {
    const response = new Response(null, { status: 204 });
    const text = vi.spyOn(response, "text");
    mockFetch(({ method, path }) => method === "DELETE" && path === "/api/incidents/7" ? response : undefined);
    await expect(deleteIncident(7, new AbortController().signal)).resolves.toBeUndefined();
    expect(text).not.toHaveBeenCalled();
  });

  it("maps ASP.NET validation keys onto known incident fields", async () => {
    mockFetch(({ method }) => method === "POST"
      ? problemResponse({ errors: { "$.status": ["Status is invalid."], internal: ["ignore"] } }, 400)
      : undefined);
    await expect(createIncident(draft, new AbortController().signal)).rejects.toMatchObject({
      kind: "http", status: 400, apiProblem: true, fieldErrors: { status: "Status is invalid." },
    });
  });

  it("classifies a non-JSON proxy error as an HTTP error without exposing its body", async () => {
    mockFetch(({ path }) => path === "/health/ready"
      ? new Response("<html>Proxy diagnostic</html>", { status: 502, headers: { "Content-Type": "text/html" } })
      : undefined);
    await expect(getReadiness(new AbortController().signal)).rejects.toMatchObject({
      kind: "http", status: 502, apiProblem: false, message: "http",
    });
  });

  it("rejects a healthy response with an unexpected incident shape", async () => {
    mockFetch(({ path }) => path === "/api/incidents" ? jsonResponse([{ id: 7 }]) : undefined);
    await expect(getIncidents(new AbortController().signal)).rejects.toMatchObject({
      kind: "contract", status: 200,
    });
  });

  it("enforces the readiness deadline while the response body is still pending", async () => {
    vi.useFakeTimers();
    const body = deferred<string>();
    const response = jsonResponse({ status: "healthy" });
    const read = vi.spyOn(response, "text").mockReturnValue(body.promise);
    const mock = mockFetch(({ path }) => path === "/health/ready" ? response : undefined);
    const outcome = expect(getReadiness(new AbortController().signal)).rejects.toMatchObject({ kind: "timeout" });

    await vi.advanceTimersByTimeAsync(0);
    expect(read).toHaveBeenCalledOnce();
    await vi.advanceTimersByTimeAsync(11_999);
    expect(mock.mock.calls[0][1]?.signal?.aborted).toBe(false);
    await vi.advanceTimersByTimeAsync(1);
    await outcome;
    expect(mock.mock.calls[0][1]?.signal?.aborted).toBe(true);
    body.resolve('{"status":"healthy"}');
    await vi.advanceTimersByTimeAsync(0);
    expect(vi.getTimerCount()).toBe(0);
  });

  it("propagates caller cancellation and cleans up the deadline", async () => {
    vi.useFakeTimers();
    const pending = deferred<Response>();
    const controller = new AbortController();
    const mock = mockFetch(({ path }) => path === "/health/live" ? pending.promise : undefined);
    const outcome = expect(getLiveness(controller.signal)).rejects.toMatchObject({ kind: "aborted" });
    controller.abort();
    await outcome;
    expect(mock.mock.calls[0][1]?.signal?.aborted).toBe(true);
    pending.resolve(jsonResponse({ status: "healthy" }));
    await vi.advanceTimersByTimeAsync(0);
    expect(vi.getTimerCount()).toBe(0);
  });
});
