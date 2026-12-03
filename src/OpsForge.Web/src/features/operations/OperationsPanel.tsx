import { Box, Button, Paper, Stack, Typography } from "@mui/material";
import type { ReactNode } from "react";
import type { ApiVersion, HealthStatus } from "../../api/contracts";
import { useOperationalStatus } from "./useOperationalStatus";
import type { Observation } from "./useOperationalStatus";

function ObservationCard<T>({
  title,
  observation,
  renderValue,
  description,
}: {
  title: string;
  observation: Observation<T>;
  renderValue: (value: T) => ReactNode;
  description?: string;
}) {
  const { last, state, failure } = observation;
  const time = last === null ? null : new Date(last.at);

  return (
    <Paper component="section" aria-label={title} variant="outlined" sx={{ p: 2, minWidth: 0 }}>
      <Typography component="h3" variant="subtitle1" sx={{ fontWeight: 700 }}>{title}</Typography>
      {description && <Typography color="text.secondary" variant="body2">{description}</Typography>}
      <Box role="status" sx={{ mt: 1 }}>
        {state === "loading" && (
          <Typography variant="body2">{last ? "Refreshing…" : "Loading…"}</Typography>
        )}
        {state === "unavailable" && (
          <Typography variant="body2" color="error.main">Result unknown. {failure}</Typography>
        )}
        {last && time && (
          <>
            {state !== "observed" && (
              <Typography variant="body2" color="text.secondary">Last observed result (historical)</Typography>
            )}
            {renderValue(last.value)}
            <Typography variant="body2" color="text.secondary">
              Observed <time dateTime={time.toISOString()}>{time.toLocaleString()}</time>
            </Typography>
          </>
        )}
      </Box>
    </Paper>
  );
}

function healthResult(status: HealthStatus) {
  return (
    <Typography sx={{ fontWeight: 700 }} color={status === "healthy" ? "success.main" : "error.main"}>
      {status === "healthy" ? "Healthy" : "Unhealthy"}
    </Typography>
  );
}

function artifactIdentity(version: ApiVersion) {
  return (
    <Box component="dl" sx={{ my: 1, "& dd": { m: 0, mb: 0.75, overflowWrap: "anywhere" } }}>
      <Typography component="dt" variant="body2" sx={{ fontWeight: 700 }}>API version</Typography>
      <Typography component="dd" variant="body2">{version.version}</Typography>
      <Typography component="dt" variant="body2" sx={{ fontWeight: 700 }}>Commit SHA</Typography>
      <Typography component="dd" variant="body2">
        {version.commitSha === null ? "Not provided" : <code>{version.commitSha}</code>}
      </Typography>
      <Typography component="dt" variant="body2" sx={{ fontWeight: 700 }}>Build timestamp (UTC)</Typography>
      <Typography component="dd" variant="body2">
        {version.buildTimestampUtc === null
          ? "Not provided"
          : <time dateTime={version.buildTimestampUtc}>{version.buildTimestampUtc}</time>}
      </Typography>
    </Box>
  );
}

export function OperationsPanel() {
  const { liveness, readiness, version, refreshing, refresh } = useOperationalStatus();

  return (
    <section aria-labelledby="operational-status-title">
      <Stack direction="row" spacing={2} sx={{ alignItems: "center", justifyContent: "space-between", mb: 2 }}>
        <Typography id="operational-status-title" component="h2" variant="h5">Operational status</Typography>
        <Button onClick={() => void refresh()} disabled={refreshing} variant="outlined">Refresh status</Button>
      </Stack>
      <Box sx={{ display: "grid", gap: 2, gridTemplateColumns: { xs: "1fr", md: "repeat(3, minmax(0, 1fr))" } }}>
        <ObservationCard title="API liveness" observation={liveness} renderValue={healthResult} />
        <ObservationCard
          title="SQL readiness"
          description="Database connectivity check."
          observation={readiness}
          renderValue={healthResult}
        />
        <ObservationCard title="API artifact identity" observation={version} renderValue={artifactIdentity} />
      </Box>
    </section>
  );
}
