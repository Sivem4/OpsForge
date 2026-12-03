import {
  Alert, Box, Button, Dialog, DialogActions, DialogContent, DialogContentText, DialogTitle, Paper,
  Stack, Table, TableBody, TableCell, TableContainer, TableHead, TableRow, Typography,
} from "@mui/material";
import { useState } from "react";
import { incidentStatuses } from "../../api/contracts";
import type { Incident, IncidentDraft } from "../../api/contracts";
import { IncidentForm } from "./IncidentForm";
import { useIncidents } from "./useIncidents";

type ActiveDialog =
  | { kind: "create" }
  | { kind: "edit"; incident: Incident }
  | { kind: "delete"; incident: Incident };

const utcFormatter = new Intl.DateTimeFormat("en-GB", {
  dateStyle: "medium",
  timeStyle: "short",
  timeZone: "UTC",
});

function IncidentTime({ value }: { value: string }) {
  return <time dateTime={value}>{utcFormatter.format(new Date(value))} UTC</time>;
}

export function IncidentsPanel() {
  const { list, notice, mutating, refresh, mutate } = useIncidents();
  const [dialog, setDialog] = useState<ActiveDialog | null>(null);
  const [requestRejected, setRequestRejected] = useState(false);

  const close = () => {
    setDialog(null);
    setRequestRejected(false);
  };

  async function save(draft: IncidentDraft) {
    if (!dialog || dialog.kind === "delete") return;
    setRequestRejected(false);
    const result = await mutate(dialog.kind === "edit"
      ? { type: "update", id: dialog.incident.id, draft }
      : { type: "create", draft });
    if (result.type === "rejected") setRequestRejected(true);
    if (result.type === "close") close();
    if (result.type === "invalid") return result.fields;
  }

  async function confirmDelete(incident: Incident) {
    setRequestRejected(false);
    const result = await mutate({ type: "delete", id: incident.id });
    if (result.type === "rejected") setRequestRejected(true);
    if (result.type === "close") close();
  }

  const requestError = requestRejected ? "The API rejected the request." : undefined;
  return (
    <section aria-labelledby="incidents-title">
      <Stack spacing={2}>
        <Stack direction={{ xs: "column", sm: "row" }} spacing={1} sx={{ alignItems: { sm: "center" }, justifyContent: "space-between" }}>
          <Typography id="incidents-title" component="h2" variant="h5">Incidents</Typography>
          <Stack direction="row" spacing={1}>
            <Button onClick={() => void refresh()} disabled={list.reading || mutating} variant="outlined">
              Refresh incidents
            </Button>
            <Button onClick={() => setDialog({ kind: "create" })} disabled={mutating} variant="contained">
              Create incident
            </Button>
          </Stack>
        </Stack>
        {notice && (
          <Alert severity={notice.severity}>{notice.message}</Alert>
        )}
        {list.refreshFailed && (
          <Alert severity="warning">
            Incident list refresh failed.
            {list.items !== null && " The last loaded list may be out of date."}
          </Alert>
        )}
        {list.reading && (
          <Typography role="status" color="text.secondary">
            {list.items === null ? "Loading incidents…" : "Refreshing incidents…"}
          </Typography>
        )}
        {list.items?.length === 0 && (
          <Paper variant="outlined" sx={{ p: 3 }}>
            {list.refreshFailed ? "No incidents in the last loaded list." : "No incidents yet."}
          </Paper>
        )}
        {list.items && list.items.length > 0 && (
          <TableContainer component={Paper} variant="outlined">
            <Table aria-label="Incidents" size="small" sx={{ minWidth: 720 }}>
              <TableHead>
                <TableRow>
                  <TableCell>Incident</TableCell>
                  <TableCell>Status</TableCell>
                  <TableCell>Created</TableCell>
                  <TableCell>Updated</TableCell>
                  <TableCell align="right">Actions</TableCell>
                </TableRow>
              </TableHead>
              <TableBody>
                {list.items.map((incident) => (
                  <TableRow key={incident.id}>
                    <TableCell component="th" scope="row" sx={{ overflowWrap: "anywhere", maxWidth: 360 }}>
                      <Typography variant="body2" sx={{ fontWeight: 700 }}>{incident.title}</Typography>
                      {incident.description && (
                        <Typography variant="body2" color="text.secondary" sx={{ whiteSpace: "pre-wrap" }}>
                          {incident.description}
                        </Typography>
                      )}
                    </TableCell>
                    <TableCell>{incidentStatuses[incident.status]}</TableCell>
                    <TableCell><IncidentTime value={incident.createdAtUtc} /></TableCell>
                    <TableCell><IncidentTime value={incident.updatedAtUtc} /></TableCell>
                    <TableCell align="right">
                      <Box sx={{ whiteSpace: "nowrap" }}>
                        <Button size="small" aria-label={`Edit ${incident.title}`} disabled={mutating}
                          onClick={() => setDialog({ kind: "edit", incident })}>Edit</Button>
                        <Button size="small" aria-label={`Delete ${incident.title}`} disabled={mutating}
                          onClick={() => setDialog({ kind: "delete", incident })}>Delete</Button>
                      </Box>
                    </TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          </TableContainer>
        )}
      </Stack>
      {dialog && dialog.kind !== "delete" && (
        <IncidentForm
          incident={dialog.kind === "edit" ? dialog.incident : undefined}
          busy={mutating}
          requestError={requestError}
          onClose={close}
          onSave={save}
        />
      )}
      {dialog?.kind === "delete" && (
        <Dialog
          open
          onClose={mutating ? undefined : close}
          aria-labelledby="delete-incident-title"
          aria-describedby="delete-incident-description"
        >
          <DialogTitle id="delete-incident-title">Delete incident?</DialogTitle>
          <DialogContent>
            <DialogContentText id="delete-incident-description">Delete “{dialog.incident.title}”?</DialogContentText>
            {requestError && <Alert severity="error" sx={{ mt: 2 }}>{requestError}</Alert>}
          </DialogContent>
          <DialogActions>
            <Button onClick={close} disabled={mutating} autoFocus>Cancel</Button>
            <Button onClick={() => void confirmDelete(dialog.incident)} disabled={mutating} color="error" variant="contained">
              Delete
            </Button>
          </DialogActions>
        </Dialog>
      )}
    </section>
  );
}
