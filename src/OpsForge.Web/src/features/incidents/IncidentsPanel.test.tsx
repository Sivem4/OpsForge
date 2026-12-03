import { act, fireEvent, render, screen, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { describe, expect, it } from "vitest";
import type { Incident, IncidentDraft } from "../../api/contracts";
import { deferred, jsonResponse, mockFetch, problemResponse } from "../../test/setup";
import { IncidentsPanel } from "./IncidentsPanel";

const path = "/api/incidents";
const incident: Incident = {
  id: 7,
  title: "Queue delay",
  description: "Messages awaiting delivery",
  status: "open",
  createdAtUtc: "2026-11-28T15:00:00+00:00",
  updatedAtUtc: "2026-11-28T15:05:00+00:00",
};

const incoming = { ...incident, id: 8, title: "API outage", description: null };

function createForm() {
  render(<IncidentsPanel />);
  return screen.findByRole("button", { name: "Create incident" });
}

async function enterTitle(title = incoming.title) {
  const user = userEvent.setup();
  await user.click(await createForm());
  const dialog = screen.getByRole("dialog", { name: "Create incident" });
  await user.type(within(dialog).getByRole("textbox", { name: /title/i }), title);
  return { user, dialog };
}

describe("Incident dashboard", () => {
  it("lists incidents in API order with the status and UTC timestamps", async () => {
    mockFetch(({ path: url }) => url === path ? jsonResponse([incoming, incident]) : undefined);
    render(<IncidentsPanel />);
    const table = await screen.findByRole("table", { name: "Incidents" });
    const rows = within(table).getAllByRole("row");
    expect(rows[1].textContent).toContain(incoming.title);
    expect(rows[2].textContent).toContain(incident.title);
    expect(within(rows[2]).getByText("Open")).toBeTruthy();
    expect(Array.from(rows[2].querySelectorAll("time"), (time) => time.dateTime))
      .toEqual([incident.createdAtUtc, incident.updatedAtUtc]);
    expect(rows[2].textContent).toContain("UTC");
  });

  it("shows loading followed by the empty state", async () => {
    const pending = deferred<Response>();
    mockFetch(({ path: url }) => url === path ? pending.promise : undefined);
    render(<IncidentsPanel />);
    expect(screen.getByText("Loading incidents…")).toBeTruthy();
    await act(async () => pending.resolve(jsonResponse([])));
    expect(screen.getByText("No incidents yet.")).toBeTruthy();
  });

  it("creates an incident and loads it from the refreshed list", async () => {
    let rows: Incident[] = [];
    let payload: unknown;
    mockFetch(({ method, path: url, init }) => {
      if (url !== path) return;
      if (method === "GET") return jsonResponse(rows);
      if (method === "POST") {
        payload = JSON.parse(String(init?.body)) as unknown;
        rows = [incoming];
        return jsonResponse(incoming, 201);
      }
    });
    const { user, dialog } = await enterTitle();
    await user.click(within(dialog).getByRole("button", { name: "Save incident" }));

    expect(await screen.findByText("Incident created.")).toBeTruthy();
    expect(await screen.findByText(incoming.title)).toBeTruthy();
    expect(payload).toEqual({ title: incoming.title, description: null, status: "open" });
  });

  it("edits all fields in a full PUT including a changed status and cleared description", async () => {
    const user = userEvent.setup();
    let item = incident;
    let payload: unknown;
    mockFetch(({ method, path: url, init }) => {
      if (method === "GET" && url === path) return jsonResponse([item]);
      if (method === "PUT" && url === path + "/7") {
        const body = JSON.parse(String(init?.body)) as IncidentDraft;
        payload = body;
        item = { ...item, ...body };
        return jsonResponse(item);
      }
    });
    render(<IncidentsPanel />);
    await user.click(await screen.findByRole("button", { name: "Edit Queue delay" }));
    const dialog = within(screen.getByRole("dialog", { name: "Edit incident" }));
    await user.clear(dialog.getByRole("textbox", { name: /title/i }));
    await user.type(dialog.getByRole("textbox", { name: /title/i }), "Queue investigation");
    await user.clear(dialog.getByRole("textbox", { name: "Description" }));
    await user.selectOptions(dialog.getByRole("combobox", { name: "Status" }), "inProgress");
    await user.click(dialog.getByRole("button", { name: "Save incident" }));

    expect(await screen.findByText("Incident updated.")).toBeTruthy();
    expect(await screen.findByText("Queue investigation")).toBeTruthy();
    expect(screen.getByText("In Progress")).toBeTruthy();
    expect(payload).toEqual({ title: "Queue investigation", description: null, status: "inProgress" });
  });

  it("requires delete confirmation and removes the incident after 204", async () => {
    const user = userEvent.setup();
    let deleted = false;
    const mock = mockFetch(({ method, path: url }) => {
      if (method === "GET" && url === path) return jsonResponse(deleted ? [] : [incident]);
      if (method === "DELETE" && url === path + "/7") {
        deleted = true;
        return new Response(null, { status: 204 });
      }
    });
    render(<IncidentsPanel />);
    await user.click(await screen.findByRole("button", { name: "Delete Queue delay" }));
    let dialog = within(screen.getByRole("dialog", { name: "Delete incident?" }));
    await user.click(dialog.getByRole("button", { name: "Cancel" }));
    expect(mock.mock.calls.some(([, init]) => init?.method === "DELETE")).toBe(false);
    await user.click(screen.getByRole("button", { name: "Delete Queue delay" }));
    dialog = within(screen.getByRole("dialog", { name: "Delete incident?" }));
    await user.click(dialog.getByRole("button", { name: "Delete" }));

    expect(await screen.findByText("Incident deleted.")).toBeTruthy();
    expect(await screen.findByText("No incidents yet.")).toBeTruthy();
  });

  it("shows field validation without losing entered text", async () => {
    mockFetch(({ method }) => {
      if (method === "GET") return jsonResponse([]);
      if (method === "POST") return problemResponse({ errors: { title: ["Title rejected by the API."] } }, 400);
    });
    const { user, dialog } = await enterTitle("Keep this draft");
    const fields = within(dialog);
    await user.click(fields.getByRole("button", { name: "Save incident" }));
    expect(await fields.findByText("Title rejected by the API.")).toBeTruthy();
    const title = fields.getByRole<HTMLInputElement>("textbox", { name: /title/i });
    expect(title.value).toBe("Keep this draft");
  });

  it("reconciles an ambiguous mutation failure without retrying the mutation", async () => {
    let reads = 0;
    let submissions = 0;
    mockFetch(({ method }) => {
      if (method === "GET") return jsonResponse(++reads === 1 ? [] : [incoming]);
      if (method === "POST") {
        submissions += 1;
        return problemResponse({ title: "An unexpected error occurred." }, 500);
      }
    });
    const { user, dialog } = await enterTitle();
    await user.click(within(dialog).getByRole("button", { name: "Save incident" }));
    expect(await screen.findByText(/Could not confirm whether the change was saved/)).toBeTruthy();
    expect(await screen.findByText(incoming.title)).toBeTruthy();
    expect(submissions).toBe(1);
    expect(reads).toBe(2);
  });

  it("blocks two submit events in the same React update while a mutation is pending", async () => {
    const pending = deferred<Response>();
    let submissions = 0;
    mockFetch(({ method }) => {
      if (method === "GET") return jsonResponse([]);
      if (method === "POST") {
        submissions += 1;
        return pending.promise;
      }
    });
    const { dialog } = await enterTitle();
    const form = dialog.querySelector("form");
    if (!form) throw new Error("Missing incident form.");
    act(() => {
      fireEvent.submit(form);
      fireEvent.submit(form);
    });
    expect(submissions).toBe(1);
    expect(within(dialog).getByRole<HTMLButtonElement>("button", { name: "Save incident" }).disabled).toBe(true);

    await act(async () => pending.resolve(jsonResponse(incoming, 201)));
    expect(await screen.findByText("Incident created.")).toBeTruthy();
  });

  it("reconciles the list when an incident disappears before its update", async () => {
    const user = userEvent.setup();
    let missing = false;
    mockFetch(({ method, path: url }) => {
      if (method === "GET" && url === path) return jsonResponse(missing ? [] : [incident]);
      if (method === "PUT" && url === path + "/7") {
        missing = true;
        return problemResponse({}, 404);
      }
    });
    render(<IncidentsPanel />);
    await user.click(await screen.findByRole("button", { name: "Edit Queue delay" }));
    await user.click(screen.getByRole("button", { name: "Save incident" }));
    expect(await screen.findByText("This incident no longer exists.")).toBeTruthy();
    expect(await screen.findByText("No incidents yet.")).toBeTruthy();
  });

  it("preserves confirmed success and offers manual refresh when the list refresh fails", async () => {
    const user = userEvent.setup();
    let reads = 0;
    let submissions = 0;
    mockFetch(({ method }) => {
      if (method === "GET") {
        reads += 1;
        if (reads === 2) return problemResponse({}, 500);
        return jsonResponse(reads === 1 ? [incident] : [incoming, incident]);
      }
      if (method === "POST") {
        submissions += 1;
        return jsonResponse(incoming, 201);
      }
    });
    render(<IncidentsPanel />);
    await screen.findByText(incident.title);
    await user.click(screen.getByRole("button", { name: "Create incident" }));
    await user.type(screen.getByRole("textbox", { name: /title/i }), incoming.title);
    await user.click(screen.getByRole("button", { name: "Save incident" }));

    expect(await screen.findByText(/Incident list refresh failed.*may be out of date/)).toBeTruthy();
    expect(screen.getByText("Incident created.")).toBeTruthy();
    expect(screen.getByText(incident.title)).toBeTruthy();
    expect(screen.queryByText(/Could not confirm/)).toBeNull();

    await user.click(screen.getByRole("button", { name: "Refresh incidents" }));
    expect(await screen.findByText(incoming.title)).toBeTruthy();
    expect(screen.queryByText(/Incident list refresh failed/)).toBeNull();
    expect(screen.getByText("Incident created.")).toBeTruthy();
    expect(submissions).toBe(1);
  });

  it("keeps the post-mutation list when an older read resolves despite cancellation", async () => {
    const user = userEvent.setup();
    const old = deferred<Response>();
    let reads = 0;
    let oldSignal: AbortSignal | null | undefined;
    mockFetch(({ method, init }) => {
      if (method === "GET") {
        reads += 1;
        if (reads === 1) return jsonResponse([incident]);
        if (reads === 2) {
          oldSignal = init?.signal;
          return old.promise;
        }
        return jsonResponse([incoming, incident]);
      }
      if (method === "POST") return jsonResponse(incoming, 201);
    });
    render(<IncidentsPanel />);
    await screen.findByText(incident.title);
    await user.click(screen.getByRole("button", { name: "Refresh incidents" }));
    expect(reads).toBe(2);
    expect(oldSignal?.aborted).toBe(false);

    await user.click(screen.getByRole("button", { name: "Create incident" }));
    await user.type(screen.getByRole("textbox", { name: /title/i }), incoming.title);
    await user.click(screen.getByRole("button", { name: "Save incident" }));
    expect(await screen.findByText(incoming.title)).toBeTruthy();
    expect(oldSignal?.aborted).toBe(true);

    await act(async () => old.resolve(jsonResponse([{ ...incident, title: "Obsolete result" }])));
    expect(screen.getByText(incoming.title)).toBeTruthy();
    expect(screen.queryByText("Obsolete result")).toBeNull();
  });


  it("restores an interrupted list read after validation rejects a mutation", async () => {
    const initial = deferred<Response>();
    const rejection = deferred<Response>();
    const replacement = deferred<Response>();
    let reads = 0;
    let initialSignal: AbortSignal | null | undefined;
    const mock = mockFetch(({ method, init }) => {
      if (method === "GET") {
        reads += 1;
        if (reads === 1) {
          initialSignal = init?.signal;
          return initial.promise;
        }
        if (reads === 2) return replacement.promise;
      }
      if (method === "POST") return rejection.promise;
    });

    const { user, dialog } = await enterTitle("Keep this pending draft");
    const fields = within(dialog);
    const description = fields.getByRole<HTMLTextAreaElement>("textbox", { name: "Description" });
    await user.type(description, "Keep this description");
    expect(reads).toBe(1);
    expect(initialSignal?.aborted).toBe(false);

    await user.click(fields.getByRole("button", { name: "Save incident" }));
    expect(initialSignal?.aborted).toBe(true);
    expect(reads).toBe(1);
    await act(async () => rejection.resolve(problemResponse({ errors: { title: ["Title rejected by the API."] } }, 400)));
    expect(fields.getByText("Title rejected by the API.")).toBeTruthy();
    expect(fields.getByRole<HTMLInputElement>("textbox", { name: /title/i }).value).toBe("Keep this pending draft");
    expect(description.value).toBe("Keep this description");
    expect(reads).toBe(2);

    await act(async () => replacement.resolve(jsonResponse([incident])));
    expect(screen.getByText(incident.title)).toBeTruthy();
    expect(fields.getByText("Title rejected by the API.")).toBeTruthy();

    await act(async () => initial.resolve(jsonResponse([incoming])));
    expect(screen.getByText(incident.title)).toBeTruthy();
    expect(screen.queryByText(incoming.title)).toBeNull();
    expect(mock.mock.calls.filter(([, init]) => init?.method === "POST")).toHaveLength(1);
  });

  it("keeps a definite request rejection inside the dialog that submitted it", async () => {
    const user = userEvent.setup();
    let reads = 0;
    mockFetch(({ method }) => {
      if (method === "GET") {
        reads += 1;
        return jsonResponse([incident]);
      }
      if (method === "POST") return problemResponse({ errors: { request: ["Invalid request."] } }, 400);
    });
    render(<IncidentsPanel />);
    await screen.findByText(incident.title);
    await user.click(screen.getByRole("button", { name: "Create incident" }));
    const createDialog = within(screen.getByRole("dialog", { name: "Create incident" }));
    await user.type(createDialog.getByRole("textbox", { name: /title/i }), "Rejected request");
    await user.click(createDialog.getByRole("button", { name: "Save incident" }));
    expect(await createDialog.findByText("The API rejected the request.")).toBeTruthy();
    await user.click(createDialog.getByRole("button", { name: "Cancel" }));

    expect(screen.queryByText("The API rejected the request.")).toBeNull();
    await user.click(screen.getByRole("button", { name: "Edit Queue delay" }));
    const editDialog = within(screen.getByRole("dialog", { name: "Edit incident" }));
    expect(editDialog.queryByText("The API rejected the request.")).toBeNull();
    expect(reads).toBe(1);
  });

  it("reconciles an unexpected 408 ProblemDetails response without repeating the mutation", async () => {
    let reads = 0;
    let submissions = 0;
    mockFetch(({ method }) => {
      if (method === "GET") return jsonResponse(++reads === 1 ? [] : [incoming]);
      if (method === "POST") {
        submissions += 1;
        return problemResponse({ title: "Request Timeout" }, 408);
      }
    });
    const { user, dialog } = await enterTitle();
    await user.click(within(dialog).getByRole("button", { name: "Save incident" }));

    expect(await screen.findByText(/Could not confirm whether the change was saved/)).toBeTruthy();
    expect(await screen.findByText(incoming.title)).toBeTruthy();
    expect(screen.queryByText("The API rejected the request.")).toBeNull();
    await user.click(screen.getByRole("button", { name: "Edit API outage" }));
    expect(screen.getByRole("dialog", { name: "Edit incident" })).toBeTruthy();
    expect(screen.getByText(/Could not confirm whether the change was saved/)).toBeTruthy();
    expect(submissions).toBe(1);
    expect(reads).toBe(2);
  });
});
