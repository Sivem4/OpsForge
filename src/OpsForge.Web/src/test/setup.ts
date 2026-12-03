import { cleanup } from "@testing-library/react";
import { afterEach, beforeEach, expect, vi } from "vitest";

type FetchCall = { path: string; method: string; init?: RequestInit };
type FetchHandler = (call: FetchCall) => Response | Promise<Response> | undefined;
const unexpected: string[] = [];

export function mockFetch(handler: FetchHandler) {
  const mock = vi.fn((path: string, init?: RequestInit): Promise<Response> => {
    const method = init?.method ?? "GET";
    const allowedPath = /^(?:\/api\/incidents(?:\/[1-9]\d*)?|\/api\/version|\/health\/(?:live|ready))$/;
    const label = `${method} ${String(path)}`;
    if (typeof path === "string" && allowedPath.test(path)) {
      const result = handler({ path, method, init });
      if (result !== undefined) return Promise.resolve(result);
    }
    unexpected.push(label);
    return Promise.reject(new Error("Unexpected fetch: " + label));
  });
  vi.stubGlobal("fetch", mock);
  return mock;
}

export function jsonResponse(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

export function problemResponse(body: object, status: number) {
  return new Response(JSON.stringify({ status, ...body }), {
    status,
    headers: { "Content-Type": "application/problem+json" },
  });
}

export function deferred<T>() {
  let resolve!: (value: T) => void;
  const promise = new Promise<T>((settle) => { resolve = settle; });
  return { promise, resolve };
}

beforeEach(() => {
  unexpected.length = 0;
  mockFetch(() => undefined);
});

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  vi.useRealTimers();
  expect(unexpected, "Unexpected network requests").toEqual([]);
});
