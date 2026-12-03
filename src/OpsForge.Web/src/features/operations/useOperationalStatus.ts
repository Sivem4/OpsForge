import { useCallback, useEffect, useRef, useState } from "react";
import type { ApiVersion, HealthStatus } from "../../api/contracts";
import { RequestFailure } from "../../api/http";
import { getApiVersion, getLiveness, getReadiness } from "../../api/opsforge";

export type Observation<T> = {
  last: { value: T; at: number } | null;
  state: "loading" | "observed" | "unavailable";
  failure: string | null;
};

function initialObservation<T>(): Observation<T> {
  return { last: null, state: "loading", failure: null };
}

function failureDescription(error: unknown): string {
  if (error instanceof RequestFailure) {
    if (error.kind === "transport") return "Could not reach the API or proxy.";
    if (error.kind === "timeout") return "Request timed out.";
    if (error.kind === "http") {
      const origin = error.apiProblem ? "API" : "API or proxy";
      return `Unexpected HTTP response from the ${origin} (${error.status}).`;
    }
  }
  return "Unexpected API or proxy response.";
}

export function useOperationalStatus() {
  const [liveness, setLiveness] = useState(initialObservation<"healthy">);
  const [readiness, setReadiness] = useState(initialObservation<HealthStatus>);
  const [version, setVersion] = useState(initialObservation<ApiVersion>);
  const [refreshing, setRefreshing] = useState(true);
  const inFlight = useRef<{ controller: AbortController; generation: number } | null>(null);
  const generation = useRef(0);

  const refresh = useCallback(async () => {
    if (inFlight.current) return;

    const controller = new AbortController();
    const started = ++generation.current;
    inFlight.current = { controller, generation: started };
    setRefreshing(true);

    const current = () => inFlight.current?.generation === started && !controller.signal.aborted;
    async function observe<T>(
      read: (signal: AbortSignal) => Promise<T>,
      set: React.Dispatch<React.SetStateAction<Observation<T>>>,
    ) {
      set((previous) => ({ ...previous, state: "loading", failure: null }));
      try {
        const value = await read(controller.signal);
        if (!current()) return;
        set({ last: { value, at: Date.now() }, state: "observed", failure: null });
      } catch (error) {
        if (!current()) return;
        set((previous) => ({
          ...previous,
          state: "unavailable",
          failure: failureDescription(error),
        }));
      }
    }

    try {
      await Promise.all([
        observe(getLiveness, setLiveness),
        observe(getReadiness, setReadiness),
        observe(getApiVersion, setVersion),
      ]);
    } finally {
      if (current()) {
        inFlight.current = null;
        setRefreshing(false);
      }
    }
  }, []);

  useEffect(() => {
    void refresh();
    return () => {
      const active = inFlight.current;
      inFlight.current = null;
      active?.controller.abort();
    };
  }, [refresh]);

  return { liveness, readiness, version, refreshing, refresh };
}
