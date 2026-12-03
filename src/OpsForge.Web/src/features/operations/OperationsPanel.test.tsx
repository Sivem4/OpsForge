import { StrictMode } from "react";
import { act, fireEvent, render, screen, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, it } from "vitest";
import { deferred, jsonResponse, mockFetch } from "../../test/setup";
import { OperationsPanel } from "./OperationsPanel";

const sha = "0123456789abcdef0123456789abcdef01234567";
const metadata = { version: "0.1.0", commitSha: sha, buildTimestampUtc: "2026-11-30T17:00:00Z" };

function operationalResponse(path: string) {
  if (path === "/health/live" || path === "/health/ready") return jsonResponse({ status: "healthy" });
  if (path === "/api/version") return jsonResponse(metadata);
}

const card = (name: string) => within(screen.getByRole("region", { name }));

describe("Operational status", () => {
  it("shows healthy liveness and readiness and the API artifact identity", async () => {
    mockFetch(({ path }) => operationalResponse(path));
    render(<OperationsPanel />);
    expect(await card("API liveness").findByText("Healthy")).toBeTruthy();
    expect(await card("SQL readiness").findByText("Healthy")).toBeTruthy();
    const version = card("API artifact identity");
    expect(await version.findByText("0.1.0")).toBeTruthy();
    expect(version.getByText(sha)).toBeTruthy();
    expect(version.getByText(metadata.buildTimestampUtc)).toBeTruthy();
  });

  it("shows a valid readiness 503 without hiding liveness or version", async () => {
    const readiness = deferred<Response>();
    mockFetch(({ path }) => path === "/health/ready" ? readiness.promise : operationalResponse(path));
    render(<OperationsPanel />);

    expect(await card("API liveness").findByText("Healthy")).toBeTruthy();
    expect(await card("API artifact identity").findByText("0.1.0")).toBeTruthy();
    expect(card("SQL readiness").getByText("Loading…")).toBeTruthy();
    await act(async () => readiness.resolve(jsonResponse({ status: "unhealthy" }, 503)));
    expect(card("SQL readiness").getByText("Unhealthy")).toBeTruthy();
    expect(card("SQL readiness").queryByText(/Result unknown/)).toBeNull();
  });

  it("shows an independent unknown result for a transport failure", async () => {
    mockFetch(({ path }) => path === "/health/ready"
      ? Promise.reject(new TypeError("fetch failed"))
      : operationalResponse(path));
    render(<OperationsPanel />);
    const readiness = card("SQL readiness");
    expect(await readiness.findByText("Result unknown. Could not reach the API or proxy.")).toBeTruthy();
    expect(readiness.queryByText("Unhealthy")).toBeNull();
    expect(await card("API liveness").findByText("Healthy")).toBeTruthy();
    expect(await card("API artifact identity").findByText("0.1.0")).toBeTruthy();
  });

  it("does not interpret a proxy-generated 503 as an SQL readiness observation", async () => {
    mockFetch(({ path }) => path === "/health/ready"
      ? new Response("<html>upstream unavailable</html>", { status: 503, headers: { "Content-Type": "text/html" } })
      : operationalResponse(path));
    render(<OperationsPanel />);
    expect(await card("SQL readiness").findByText("Result unknown. Unexpected API or proxy response.")).toBeTruthy();
    expect(card("SQL readiness").queryByText("Unhealthy")).toBeNull();
    expect(screen.queryByText(/upstream unavailable/)).toBeNull();
    expect(await card("API artifact identity").findByText("0.1.0")).toBeTruthy();
  });

  it("labels null commit and build timestamp as not provided", async () => {
    mockFetch(({ path }) => path === "/api/version"
      ? jsonResponse({ version: "0.1.0", commitSha: null, buildTimestampUtc: null })
      : operationalResponse(path));
    render(<OperationsPanel />);
    expect(await card("API artifact identity").findAllByText("Not provided")).toHaveLength(2);
  });

  it("keeps historical data and prevents overlapping manual refreshes", async () => {
    const user = userEvent.setup();
    const pending = deferred<Response>();
    let checks = 0;
    const mock = mockFetch(({ path }) => {
      if (path === "/health/ready" && ++checks === 2) return pending.promise;
      return operationalResponse(path);
    });
    render(<OperationsPanel />);
    await card("SQL readiness").findByText("Healthy");
    await card("API artifact identity").findByText("0.1.0");
    const button = screen.getByRole<HTMLButtonElement>("button", { name: "Refresh status" });
    const firstTime = card("SQL readiness").getByText(/Observed/).querySelector("time")?.dateTime;

    await user.click(button);
    expect(button.disabled).toBe(true);
    fireEvent.click(button);
    expect(mock).toHaveBeenCalledTimes(6);

    await act(async () => pending.resolve(new Response(null, { status: 502 })));
    const readiness = card("SQL readiness");
    expect(readiness.getByText(/Result unknown/)).toBeTruthy();
    expect(readiness.getByText("Last observed result (historical)")).toBeTruthy();
    expect(readiness.getByText("Healthy")).toBeTruthy();
    expect(readiness.getByText(/Observed/).querySelector("time")?.dateTime).toBe(firstTime);
    expect(button.disabled).toBe(false);
  });

  it("cancels obsolete StrictMode observations and releases pending work on unmount", async () => {
    const user = userEvent.setup();
    const obsolete = deferred<Response>();
    const pending = deferred<Response>();
    const signals: (AbortSignal | null | undefined)[] = [];
    let probes = 0;
    mockFetch(({ path, init }) => {
      if (path === "/health/ready") {
        signals.push(init?.signal);
        probes += 1;
        if (probes === 1) return obsolete.promise;
        if (probes === 3) return pending.promise;
      }
      return operationalResponse(path);
    });

    const view = render(<StrictMode><OperationsPanel /></StrictMode>);
    await card("SQL readiness").findByText("Healthy");
    await card("API artifact identity").findByText("0.1.0");
    expect(signals[0]?.aborted).toBe(true);
    expect(signals[1]?.aborted).toBe(false);

    await act(async () => obsolete.resolve(jsonResponse({ status: "unhealthy" }, 503)));
    expect(card("SQL readiness").getByText("Healthy")).toBeTruthy();
    expect(card("SQL readiness").queryByText("Unhealthy")).toBeNull();

    await user.click(screen.getByRole("button", { name: "Refresh status" }));
    expect(signals[2]?.aborted).toBe(false);
    view.unmount();
    expect(signals[2]?.aborted).toBe(true);
    await act(async () => pending.resolve(jsonResponse({ status: "healthy" })));
  });
});
