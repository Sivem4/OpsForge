import { useCallback, useEffect, useRef, useState } from "react";
import type { FieldErrors, Incident, IncidentDraft } from "../../api/contracts";
import { RequestFailure } from "../../api/http";
import { createIncident, deleteIncident, getIncidents, updateIncident } from "../../api/opsforge";

type Mutation =
  | { type: "create"; draft: IncidentDraft }
  | { type: "update"; id: number; draft: IncidentDraft }
  | { type: "delete"; id: number };
type MutationResult = { type: "close" | "keep" | "rejected" } | { type: "invalid"; fields: FieldErrors };
type Notice = { severity: "success" | "warning"; message: string };
type IncidentList = { items: Incident[] | null; reading: boolean; refreshFailed: boolean };

const successMessages = {
  create: "Incident created.",
  update: "Incident updated.",
  delete: "Incident deleted.",
};

export function useIncidents() {
  const [list, setList] = useState<IncidentList>({
    items: null,
    reading: true,
    refreshFailed: false,
  });
  const [notice, setNotice] = useState<Notice | null>(null);
  const [mutating, setMutating] = useState(false);
  const readGeneration = useRef(0);
  const readController = useRef<AbortController | null>(null);
  const mutationController = useRef<AbortController | null>(null);

  const invalidateRead = useCallback(() => {
    readGeneration.current += 1;
    readController.current?.abort();
    readController.current = null;
  }, []);

  const refresh = useCallback(async () => {
    invalidateRead();
    const generation = readGeneration.current;
    const controller = new AbortController();
    readController.current = controller;
    setList((current) => ({ ...current, reading: true }));

    try {
      const items = await getIncidents(controller.signal);
      if (readGeneration.current === generation) {
        setList({ items, reading: false, refreshFailed: false });
      }
    } catch {
      if (readGeneration.current === generation) {
        setList((current) => ({ ...current, reading: false, refreshFailed: true }));
      }
    } finally {
      if (readController.current === controller) readController.current = null;
    }
  }, [invalidateRead]);

  useEffect(() => {
    void refresh();
    return () => {
      invalidateRead();
      mutationController.current?.abort();
      mutationController.current = null;
    };
  }, [invalidateRead, refresh]);

  async function mutate(mutation: Mutation): Promise<MutationResult> {
    if (mutationController.current) return { type: "keep" };
    const controller = new AbortController();
    mutationController.current = controller;
    const interruptedRead = readController.current !== null;
    invalidateRead();
    const invalidatedGeneration = readGeneration.current;
    setList((current) => ({ ...current, reading: false }));
    setMutating(true);
    setNotice(null);

    const close = { type: "close" } as const;
    try {
      switch (mutation.type) {
        case "create":
          await createIncident(mutation.draft, controller.signal);
          break;
        case "update":
          await updateIncident(mutation.id, mutation.draft, controller.signal);
          break;
        case "delete":
          await deleteIncident(mutation.id, controller.signal);
          break;
      }
      if (controller.signal.aborted) return { type: "keep" };
      setNotice({ severity: "success", message: successMessages[mutation.type] });
      void refresh();
      return close;
    } catch (error) {
      if (controller.signal.aborted) return { type: "keep" };
      if (error instanceof RequestFailure && error.kind === "http" && error.apiProblem) {
        if (error.status === 404 && mutation.type !== "create") {
          setNotice({ severity: "warning", message: "This incident no longer exists." });
          void refresh();
          return close;
        }
        if (error.status === 400) {
          if (interruptedRead && readGeneration.current === invalidatedGeneration) void refresh();
          if (Object.keys(error.fieldErrors).length > 0) {
            return { type: "invalid", fields: error.fieldErrors };
          }
          return { type: "rejected" };
        }
      }

      setNotice({
        severity: "warning",
        message: "Could not confirm whether the change was saved. Check the refreshed list before trying again.",
      });
      void refresh();
      return close;
    } finally {
      if (mutationController.current === controller) {
        mutationController.current = null;
        setMutating(false);
      }
    }
  }

  return { list, notice, mutating, refresh, mutate };
}
