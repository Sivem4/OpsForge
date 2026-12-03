import {
  Alert, Button, Dialog, DialogActions, DialogContent, DialogTitle, FormControl, FormHelperText,
  InputLabel, NativeSelect, Stack, TextField,
} from "@mui/material";
import { useState } from "react";
import type { FormEvent } from "react";
import { incidentLimits, incidentStatuses, isIncidentStatus } from "../../api/contracts";
import type { FieldErrors, Incident, IncidentDraft, IncidentStatus } from "../../api/contracts";

export function IncidentForm({
  incident,
  busy,
  requestError,
  onClose,
  onSave,
}: {
  incident?: Incident;
  busy: boolean;
  requestError?: string;
  onClose: () => void;
  onSave: (draft: IncidentDraft) => Promise<FieldErrors | undefined>;
}) {
  const [title, setTitle] = useState(incident?.title ?? "");
  const [description, setDescription] = useState(incident?.description ?? "");
  const [status, setStatus] = useState<IncidentStatus>(incident?.status ?? "open");
  const [errors, setErrors] = useState<FieldErrors>({});

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const validation: FieldErrors = {};
    if (!title.trim()) {
      validation.title = "Enter a title.";
    } else if (title.length > incidentLimits.title) {
      validation.title = `Use at most ${incidentLimits.title} characters.`;
    }
    if (description.length > incidentLimits.description) {
      validation.description = `Use at most ${incidentLimits.description} characters.`;
    }
    setErrors(validation);
    if (Object.keys(validation).length > 0) return;

    const fields = await onSave({ title, description: description.trim() ? description : null, status });
    if (fields) setErrors(fields);
  }

  return (
    <Dialog open onClose={busy ? undefined : onClose} fullWidth maxWidth="sm" aria-labelledby="incident-form-title">
      <DialogTitle id="incident-form-title">{incident ? "Edit incident" : "Create incident"}</DialogTitle>
      <form onSubmit={(event) => void submit(event)} noValidate>
        <DialogContent>
          <Stack spacing={2} sx={{ pt: 1 }}>
            {requestError && <Alert severity="error">{requestError}</Alert>}
            <TextField
              id="incident-title"
              label="Title"
              autoFocus
              required
              value={title}
              disabled={busy}
              onChange={(event) => setTitle(event.target.value)}
              error={Boolean(errors.title)}
              helperText={errors.title}
            />
            <TextField
              id="incident-description"
              label="Description"
              multiline
              minRows={3}
              value={description}
              disabled={busy}
              onChange={(event) => setDescription(event.target.value)}
              error={Boolean(errors.description)}
              helperText={errors.description}
            />
            <FormControl variant="standard" error={Boolean(errors.status)}>
              <InputLabel htmlFor="incident-status">Status</InputLabel>
              <NativeSelect
                inputProps={{ id: "incident-status", "aria-describedby": errors.status ? "incident-status-error" : undefined }}
                disabled={busy}
                value={status}
                onChange={(event) => {
                  if (isIncidentStatus(event.target.value)) setStatus(event.target.value);
                }}
              >
                {Object.entries(incidentStatuses).map(([value, label]) => (
                  <option value={value} key={value}>{label}</option>
                ))}
              </NativeSelect>
              {errors.status && <FormHelperText id="incident-status-error">{errors.status}</FormHelperText>}
            </FormControl>
          </Stack>
        </DialogContent>
        <DialogActions>
          <Button onClick={onClose} disabled={busy}>Cancel</Button>
          <Button type="submit" disabled={busy} variant="contained">Save incident</Button>
        </DialogActions>
      </form>
    </Dialog>
  );
}
