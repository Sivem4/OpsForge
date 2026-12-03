import type { ApiVersion, HealthStatus, Incident, IncidentDraft } from "./contracts";
import { isApiVersion, isHealthResult, isIncident } from "./contracts";
import { request } from "./http";

const incidentTimeout = 15_000;
const incidentPath = "/api/incidents";
const decodeIncident = (value: unknown) => isIncident(value) ? value : undefined;

export function getIncidents(signal: AbortSignal): Promise<Incident[]> {
  return request(incidentPath, {
    signal,
    timeoutMs: incidentTimeout,
    statuses: [200],
    decode: (value) => Array.isArray(value) && value.every(isIncident) ? value : undefined,
  });
}

export function createIncident(body: IncidentDraft, signal: AbortSignal): Promise<Incident> {
  return request(incidentPath, {
    method: "POST",
    body,
    signal,
    timeoutMs: incidentTimeout,
    statuses: [201],
    decode: decodeIncident,
  });
}

export function updateIncident(
  id: number,
  body: IncidentDraft,
  signal: AbortSignal,
): Promise<Incident> {
  return request(`${incidentPath}/${id}`, {
    method: "PUT",
    body,
    signal,
    timeoutMs: incidentTimeout,
    statuses: [200],
    decode: (value) => isIncident(value) && value.id === id ? value : undefined,
  });
}

export async function deleteIncident(id: number, signal: AbortSignal): Promise<void> {
  await request(`${incidentPath}/${id}`, {
    method: "DELETE",
    signal,
    timeoutMs: incidentTimeout,
    statuses: [204],
    decode: () => null,
  });
}

export function getLiveness(signal: AbortSignal): Promise<"healthy"> {
  return request("/health/live", {
    signal,
    timeoutMs: 5_000,
    statuses: [200],
    decode: (value) => isHealthResult(value, "healthy") ? value.status : undefined,
  });
}

export function getReadiness(signal: AbortSignal): Promise<HealthStatus> {
  return request("/health/ready", {
    signal,
    timeoutMs: 12_000,
    statuses: [200, 503],
    decode: (value, status) => {
      const expected = status === 200 ? "healthy" : "unhealthy";
      return isHealthResult(value, expected) ? value.status : undefined;
    },
  });
}

export function getApiVersion(signal: AbortSignal): Promise<ApiVersion> {
  return request("/api/version", {
    signal,
    timeoutMs: 5_000,
    statuses: [200],
    decode: (value) => isApiVersion(value) ? value : undefined,
  });
}
