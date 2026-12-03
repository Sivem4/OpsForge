import type { FieldErrors, IncidentField } from "./contracts";
import { isRecord } from "./contracts";

export type RequestFailureKind = "aborted" | "timeout" | "transport" | "http" | "contract";

export class RequestFailure extends Error {
  constructor(
    public readonly kind: RequestFailureKind,
    public readonly status: number | null = null,
    public readonly fieldErrors: FieldErrors = {},
    public readonly apiProblem = false,
  ) {
    super(kind);
    this.name = "RequestFailure";
  }
}

type RequestOptions<T> = {
  method?: "GET" | "POST" | "PUT" | "DELETE";
  body?: object;
  signal: AbortSignal;
  timeoutMs: number;
  statuses: readonly number[];
  decode: (body: unknown, status: number) => T | undefined;
};

async function readJson(response: Response): Promise<unknown> {
  const text = await response.text();
  try {
    return JSON.parse(text) as unknown;
  } catch {
    return undefined;
  }
}

function validationErrors(value: unknown): FieldErrors {
  const fields: IncidentField[] = ["title", "description", "status"];
  const result: FieldErrors = {};
  if (!isRecord(value)) return result;

  for (const field of fields) {
    const messages = value[field] ?? value["$." + field];
    if (Array.isArray(messages)) {
      const first = messages.find(
        (message: unknown): message is string => typeof message === "string" && message.length > 0,
      );
      if (first) result[field] = first;
    }
  }
  return result;
}

async function parseResponse<T>(response: Response, options: RequestOptions<T>): Promise<T> {
  const type = response.headers.get("content-type")?.split(";")[0].trim().toLowerCase();
  if (!options.statuses.includes(response.status)) {
    const body = type === "application/problem+json" ? await readJson(response) : undefined;
    if (isRecord(body) && body.status === response.status) {
      const fields = response.status === 400 ? validationErrors(body.errors) : {};
      throw new RequestFailure("http", response.status, fields, true);
    }
    throw new RequestFailure("http", response.status);
  }

  if (response.status !== 204 && type !== "application/json") {
    throw new RequestFailure("contract", response.status);
  }
  const body = response.status === 204 ? undefined : await readJson(response);
  const decoded = options.decode(body, response.status);
  if (decoded === undefined) throw new RequestFailure("contract", response.status);
  return decoded;
}

export async function request<T>(
  path: `/api/${string}` | `/health/${string}`,
  options: RequestOptions<T>,
): Promise<T> {
  if (options.signal.aborted) throw new RequestFailure("aborted");

  const controller = new AbortController();
  const cancel = () => controller.abort(new RequestFailure("aborted"));
  let interrupt: () => void = () => undefined;
  const interrupted = new Promise<never>((_, reject) => {
    interrupt = () => reject(controller.signal.reason);
    controller.signal.addEventListener("abort", interrupt, { once: true });
  });
  options.signal.addEventListener("abort", cancel, { once: true });
  const timer = setTimeout(
    () => controller.abort(new RequestFailure("timeout")),
    options.timeoutMs,
  );

  try {
    const operation = fetch(path, {
      method: options.method ?? "GET",
      signal: controller.signal,
      cache: "no-store",
      headers: options.body
        ? { Accept: "application/json, application/problem+json", "Content-Type": "application/json" }
        : { Accept: "application/json, application/problem+json" },
      body: options.body === undefined ? undefined : JSON.stringify(options.body),
    }).then((response) => parseResponse(response, options));

    return await Promise.race([operation, interrupted]);
  } catch (error) {
    if (controller.signal.aborted) throw controller.signal.reason;
    if (error instanceof RequestFailure) throw error;
    throw new RequestFailure("transport");
  } finally {
    clearTimeout(timer);
    options.signal.removeEventListener("abort", cancel);
    controller.signal.removeEventListener("abort", interrupt);
  }
}
