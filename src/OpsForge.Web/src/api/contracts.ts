export const incidentStatuses = {
  open: "Open",
  inProgress: "In Progress",
  resolved: "Resolved",
} as const;

export const incidentLimits = { title: 120, description: 2000 } as const;

export type IncidentStatus = keyof typeof incidentStatuses;
export type IncidentDraft = {
  title: string;
  description: string | null;
  status: IncidentStatus;
};
export type Incident = IncidentDraft & {
  id: number;
  createdAtUtc: string;
  updatedAtUtc: string;
};
export type IncidentField = keyof IncidentDraft;
export type FieldErrors = Partial<Record<IncidentField, string>>;
export type HealthStatus = "healthy" | "unhealthy";
export type ApiVersion = {
  version: string;
  commitSha: string | null;
  buildTimestampUtc: string | null;
};

export function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function isIncidentStatus(value: unknown): value is IncidentStatus {
  return typeof value === "string" && Object.hasOwn(incidentStatuses, value);
}

function isUtcTimestamp(value: unknown): value is string {
  return (
    typeof value === "string" &&
    /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,7})?(?:Z|\+00:00)$/.test(value) &&
    Number.isFinite(Date.parse(value))
  );
}

export function isIncident(value: unknown): value is Incident {
  return (
    isRecord(value) &&
    typeof value.id === "number" &&
    Number.isInteger(value.id) &&
    value.id > 0 &&
    value.id <= 2147483647 &&
    typeof value.title === "string" &&
    (value.description === null || typeof value.description === "string") &&
    isIncidentStatus(value.status) &&
    isUtcTimestamp(value.createdAtUtc) &&
    isUtcTimestamp(value.updatedAtUtc)
  );
}

export function isApiVersion(value: unknown): value is ApiVersion {
  return (
    isRecord(value) &&
    typeof value.version === "string" &&
    value.version.trim().length > 0 &&
    (value.commitSha === null ||
      (typeof value.commitSha === "string" && /^[a-f0-9]{40}$/.test(value.commitSha))) &&
    (value.buildTimestampUtc === null ||
      (isUtcTimestamp(value.buildTimestampUtc) &&
        /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(value.buildTimestampUtc)))
  );
}

export function isHealthResult<T extends HealthStatus>(
  value: unknown,
  status: T,
): value is { status: T } {
  return isRecord(value) && Object.keys(value).length === 1 && value.status === status;
}
