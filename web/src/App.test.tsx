import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { expect, it, vi } from "vitest";
import App from "./App";
const ok = (body: unknown) => ({ ok: true, json: async () => body });
function mockApi(handler: (path: string, options: RequestInit) => unknown) {
  const fetcher = vi.fn(async (path: string, options: RequestInit) =>
    path === "/health"
      ? ok({ ok: true, gateway: "up", poll_seconds: 5 })
      : handler(path, options),
  );
  vi.stubGlobal("fetch", fetcher);
  return fetcher;
}
it("renders coverage gaps for the submitted source release with explicit UTC boundaries", async () => {
  const fetcher = mockApi((path) =>
    ok({
      dataset: "trades",
      source_version: "v2",
      requested: null,
      covered: [],
      gaps: [
        {
          range_from: "2026-09-16T00:00:00Z",
          range_to: "2026-09-17T00:00:00Z",
        },
      ],
      complete: false,
      poll_seconds: 60,
    }),
  );
  render(<App />);
  fireEvent.change(screen.getByLabelText("Source version"), {
    target: { value: "v2" },
  });
  fireEvent.click(screen.getByRole("button", { name: "Check coverage" }));
  expect(await screen.findByText("Gaps found")).toBeInTheDocument();
  expect(screen.getByText("2026-09-16T00:00:00Z")).toBeInTheDocument();
  const path = fetcher.mock.calls.find(([path]) =>
    path.startsWith("/coverage"),
  )?.[0];
  expect(
    new URL(path!, "http://local").searchParams.get("source_version"),
  ).toBe("v2");
});
it("shows failed and idle workers distinctly, including unreadable files", async () => {
  mockApi(() =>
    ok({
      poll_seconds: 10,
      source: "/status",
      summary: { failed: 1, idle: 1 },
      workers: [
        { worker: "idle-worker", state: "idle" },
        {
          worker: "failed-worker",
          state: "failed",
          error: "Source unavailable",
        },
      ],
      unreadable: [{ path: "bad.json", error: "Invalid JSON" }],
    }),
  );
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Backfills/ }));
  expect(await screen.findByText("Success · no work")).toBeInTheDocument();
  expect(screen.getByText("Failure")).toBeInTheDocument();
  expect(screen.getByText("Source unavailable")).toBeInTheDocument();
  expect(screen.getByText("bad.json")).toBeInTheDocument();
});
it("heads a 409 by its error type, not its status (#2481)", async () => {
  mockApi(() => ({
    ok: false,
    status: 409,
    json: async () => ({
      error: "TargetNotScoped",
      detail:
        "GET /ops/backfill reads this server's own stack only, so it is not available in workspace box - switch to local for it",
      transient: false,
    }),
  }));
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Backfills/ }));
  const alert = await screen.findByRole("alert");
  expect(alert).toHaveTextContent("Request failed");
  expect(alert).toHaveTextContent("switch to local for it");
  expect(alert).not.toHaveTextContent("Coverage incomplete");
});
it("builds filters from the catalog and renders a 409 with its missing range", async () => {
  const fetcher = mockApi((path) =>
    path === "/catalog"
      ? ok({
          tables: [
            {
              name: "trades",
              description: "Client fills",
              columns: [
                { name: "sym", type: "symbol", filterable: true },
                { name: "levels", type: "list", filterable: false },
              ],
            },
          ],
          operators: ["eq", "in"],
        })
      : {
          ok: false,
          status: 409,
          json: async () => ({
            detail: "missing: [2026-09-16, 2026-09-17)",
            transient: false,
          }),
        },
  );
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Desk/ }));
  await screen.findByRole("button", { name: "trades" });
  // Wait for the glimpse before adding a filter. Choosing a table runs an
  // effect that calls setFilters([]) and fires the unfiltered query; the
  // table's button is in the DOM before that effect has flushed, so a click
  // here can add a filter row the effect then wipes - after which there is
  // no Value input and the test fails with "Unable to find a label with the
  // text of: Value". It lost that race once on CI and passes on every
  // developer machine, which is what a race looks like. The glimpse landing
  // is the observable proof the effect has run.
  await waitFor(() =>
    expect(fetcher.mock.calls.some(([path]) => path === "/query")).toBe(true),
  );
  fireEvent.click(screen.getByRole("button", { name: "Add filter" }));
  expect(
    screen.queryByRole("option", { name: /levels/ }),
  ).not.toBeInTheDocument();
  // findBy, not getBy: the row is rendered by a state update the click
  // schedules, which React may flush after this line in a slow environment.
  fireEvent.change(await screen.findByLabelText("Value"), {
    target: { value: "EURUSD" },
  });
  fireEvent.change(screen.getByLabelText("Storage tier"), {
    target: { value: "hdb" },
  });
  fireEvent.click(screen.getByRole("button", { name: "Apply filters" }));
  await waitFor(() =>
    expect(screen.getByRole("alert")).toHaveTextContent(
      "missing: [2026-09-16, 2026-09-17)",
    ),
  );
  // the LAST query: the glimpse ran unfiltered as soon as the table showed
  const call = fetcher.mock.calls.filter(([path]) => path === "/query").at(-1);
  expect(JSON.parse(call![1].body as string)).toMatchObject({
    tier: "hdb",
    filters: [{ column: "sym", op: "eq", value: "EURUSD" }],
  });
});
it("shows a table's first rows as soon as it is chosen, with nothing to submit", async () => {
  // A glimpse, not a form. The catalog's tables are a panel of choices;
  // choosing one queries it - 100 rows, current session, no filters - and
  // there is no Run button to find.
  const fetcher = mockApi((path, options) =>
    path === "/catalog"
      ? ok({
          tables: [
            { name: "trades", description: "Client fills", columns: [] },
            { name: "quotes", description: "Top of book", columns: [] },
          ],
          operators: ["eq"],
        })
      : ok({
          table: JSON.parse(options.body as string).table,
          tier: "rdb",
          row_count: 1,
          truncated: false,
          rows: [{ sym: "EURUSD" }],
          poll_seconds: 10,
        }),
  );
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Desk/ }));
  expect(await screen.findByText("EURUSD")).toBeInTheDocument();
  expect(screen.queryByRole("button", { name: "Run query" })).toBeNull();
  expect(
    JSON.parse(
      fetcher.mock.calls.find(([path]) => path === "/query")![1].body as string,
    ),
  ).toEqual({ table: "trades", tier: "rdb", limit: 100, filters: [] });

  fireEvent.click(screen.getByRole("button", { name: "quotes" }));
  await waitFor(() => {
    const last = fetcher.mock.calls
      .filter(([path]) => path === "/query")
      .at(-1);
    expect(JSON.parse(last![1].body as string).table).toBe("quotes");
  });
  expect(screen.getByRole("button", { name: "quotes" })).toHaveAttribute(
    "aria-pressed",
    "true",
  );
});
it("defaults the coverage dataset to the table queried until it is typed in (WEB3-15)", async () => {
  mockApi((path, options) =>
    path === "/catalog"
      ? ok({
          tables: [
            { name: "trades", description: "Client fills", columns: [] },
            { name: "fx_markout", description: "Markouts", columns: [] },
          ],
          operators: ["eq"],
        })
      : ok({
          table: JSON.parse(options.body as string).table,
          tier: "rdb",
          row_count: 0,
          truncated: false,
          rows: [],
          poll_seconds: 10,
        }),
  );
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Desk/ }));
  fireEvent.click(await screen.findByRole("button", { name: "fx_markout" }));
  fireEvent.click(
    screen.getByLabelText(/Require complete publication coverage/),
  );
  // the table queried, not a fixed "trades"
  expect(await screen.findByLabelText("Dataset")).toHaveValue("fx_markout");
  fireEvent.click(screen.getByRole("button", { name: "trades" }));
  expect(screen.getByLabelText("Dataset")).toHaveValue("trades");
  // typed in, it stays what was typed
  fireEvent.change(screen.getByLabelText("Dataset"), {
    target: { value: "fx_markout" },
  });
  fireEvent.click(screen.getByRole("button", { name: "trades" }));
  expect(screen.getByLabelText("Dataset")).toHaveValue("fx_markout");
});
it("says when a view was updated in UTC, as every other time on the page (WEB3-17)", async () => {
  mockApi((path, options) =>
    path === "/catalog"
      ? ok({
          tables: [
            { name: "trades", description: "Client fills", columns: [] },
          ],
          operators: ["eq"],
        })
      : ok({
          table: JSON.parse(options.body as string).table,
          tier: "rdb",
          row_count: 1,
          truncated: false,
          rows: [{ sym: "EURUSD" }],
          poll_seconds: 10,
        }),
  );
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Desk/ }));
  expect(await screen.findByText("EURUSD")).toBeInTheDocument();
  await waitFor(() =>
    expect(
      screen
        .getAllByRole("status")
        .some((s) => /Updated \d{2}:\d{2}:\d{2}Z/.test(s.textContent ?? "")),
    ).toBe(true),
  );
});
it("shows reloads as temporary status rather than a permanent failure", async () => {
  mockApi(() => ({
    ok: false,
    status: 503,
    json: async () => ({ detail: "EOD reload", transient: true }),
  }));
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Queue/ }));
  expect(
    await screen.findByText("Temporarily unavailable"),
  ).toBeInTheDocument();
  expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  expect(screen.getByText("Retrying automatically.")).toBeInTheDocument();
});
it("names a gateway port that reaches the wrong process, and shows the server's fix", async () => {
  // The backend has always sent wrong_process; the UI did not know the word
  // and showed "Connecting" forever, with the fix it was sent never drawn.
  vi.stubGlobal(
    "fetch",
    vi.fn(async (path: string) =>
      path === "/health"
        ? ok({
            ok: false,
            gateway: "wrong_process",
            detail: "Point UQF_FRONTEND_STACK_ROOT at the gateway's stack",
            poll_seconds: 5,
          })
        : ok({}),
    ),
  );
  render(<App />);
  expect(await screen.findByText("Wrong process")).toBeInTheDocument();
  expect(
    screen.getByText("Point UQF_FRONTEND_STACK_ROOT at the gateway's stack"),
  ).toBeInTheDocument();
});
it("says a run whose process is gone is abandoned, not in progress", async () => {
  mockApi(() =>
    ok({
      poll_seconds: 10,
      source: "/status",
      summary: { running: 0, abandoned: 1 },
      workers: [{ worker: "killed-worker", state: "running", abandoned: true }],
      unreadable: [],
    }),
  );
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Backfills/ }));
  expect(
    await screen.findByText("Abandoned · process gone, no outcome recorded"),
  ).toBeInTheDocument();
  expect(screen.queryByText("In progress")).not.toBeInTheDocument();
});
it("sends no row limit below 1, and none per keystroke (#2017)", async () => {
  const fetcher = mockApi((path, options) =>
    path === "/catalog"
      ? ok({
          tables: [{ name: "trades", description: "", columns: [] }],
          operators: ["eq"],
          max_rows: 10000,
        })
      : ok({
          table: "trades",
          tier: "rdb",
          row_count: 0,
          truncated: false,
          rows: [],
          poll_seconds: 10,
          limit: JSON.parse(options.body as string).limit,
        }),
  );
  const limits = () =>
    fetcher.mock.calls
      .filter(([path]) => path === "/query")
      .map(([, options]) => JSON.parse(options.body as string).limit);
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Desk/ }));
  await waitFor(() => expect(limits()).toEqual([100]));
  const field = screen.getByLabelText("Row limit");
  fireEvent.change(field, { target: { value: "" } });
  await new Promise((done) => setTimeout(done, 600));
  expect(limits()).toEqual([100]);
  expect(field).toHaveAttribute("aria-invalid", "true");
  fireEvent.change(field, { target: { value: "0" } });
  for (const value of ["5", "50", "500"])
    fireEvent.change(field, { target: { value } });
  await waitFor(() => expect(limits()).toEqual([100, 500]));
  expect(field).not.toHaveAttribute("aria-invalid", "true");
  fireEvent.change(field, { target: { value: "0" } });
  fireEvent.change(field, { target: { value: "20000" } });
  await new Promise((done) => setTimeout(done, 800));
  expect(limits()).toEqual([100, 500]);
});
it("bounds the row limit by the server's own max_rows, as /catalog serves it (#3186)", async () => {
  // UQF_FRONTEND_MAX_ROWS is configurable: a server set to 50000 takes
  // 20000, which a copy of the default 10000 here used to refuse.
  const fetcher = mockApi((path, options) =>
    path === "/catalog"
      ? ok({
          tables: [{ name: "trades", description: "", columns: [] }],
          operators: ["eq"],
          max_rows: 50000,
        })
      : ok({
          table: "trades",
          tier: "rdb",
          row_count: 0,
          truncated: false,
          rows: [],
          poll_seconds: 10,
          limit: JSON.parse(options.body as string).limit,
        }),
  );
  const limits = () =>
    fetcher.mock.calls
      .filter(([path]) => path === "/query")
      .map(([, options]) => JSON.parse(options.body as string).limit);
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Desk/ }));
  await waitFor(() => expect(limits()).toEqual([100]));
  const field = screen.getByLabelText("Row limit");
  expect(field).toHaveAttribute("max", "50000");
  fireEvent.change(field, { target: { value: "20000" } });
  await waitFor(() => expect(limits()).toEqual([100, 20000]));
  fireEvent.change(field, { target: { value: "50001" } });
  await new Promise((done) => setTimeout(done, 600));
  expect(limits()).toEqual([100, 20000]);
  expect(field).toHaveAttribute("aria-invalid", "true");
});
it("says a blank slice is the unsliced rows only, not the whole dataset (#3186)", () => {
  // the server's coverage read matches "" against the rows with no slice:
  // a sliced dataset's rows are not in it
  mockApi(() => ok({}));
  render(<App />);
  expect(
    screen.getByLabelText("Slice (blank = unsliced rows only)"),
  ).toBeInTheDocument();
  expect(screen.queryByText(/whole dataset/)).not.toBeInTheDocument();
});
it("shows the server's own refusal when no status directory is configured (#3186)", async () => {
  // /ops/backfill answers 422 then, never a body with no source, so the
  // view's words are the server's, naming the variable to set
  mockApi(() => ({
    ok: false,
    status: 422,
    json: async () => ({
      error: "ValidationFailed",
      detail:
        "backfill status needs UQF_FRONTEND_STACK_ROOT set to the stack whose workers write the status files",
      transient: false,
    }),
  }));
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Backfills/ }));
  expect(
    await screen.findByText(/backfill status needs UQF_FRONTEND_STACK_ROOT/),
  ).toBeInTheDocument();
  expect(screen.queryByText(/No status directory configured/)).toBeNull();
});
it("asks a table's first glimpse for no more rows than the server's max_rows (WEB-6)", async () => {
  const fetcher = mockApi((path, options) =>
    path === "/catalog"
      ? ok({
          tables: [{ name: "trades", description: "", columns: [] }],
          operators: ["eq"],
          max_rows: 50,
        })
      : ok({
          table: "trades",
          tier: "rdb",
          row_count: 0,
          truncated: false,
          rows: [],
          poll_seconds: 10,
          limit: JSON.parse(options.body as string).limit,
        }),
  );
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Desk/ }));
  await waitFor(() =>
    expect(
      fetcher.mock.calls
        .filter(([path]) => path === "/query")
        .map(([, options]) => JSON.parse(options.body as string).limit),
    ).toEqual([50]),
  );
  const field = screen.getByLabelText("Row limit");
  expect(field).toHaveValue(50);
  expect(field).not.toHaveAttribute("aria-invalid", "true");
});
it("says an empty answer was read from the policy's window, not the whole table", async () => {
  mockApi((path) =>
    path === "/catalog"
      ? ok({
          tables: [{ name: "executions", description: "", columns: [] }],
          operators: ["eq"],
        })
      : ok({
          table: "executions",
          tier: "hdb",
          row_count: 0,
          truncated: true,
          cut_by: "window",
          window_from: "2026-12-25T18:00:00.000000000Z",
          rows: [],
          poll_seconds: 10,
        }),
  );
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Desk/ }));
  expect(
    await screen.findByText(
      /Only rows from 2026-12-25T18:00:00.000000000Z on were read.*Add a filter on time/,
    ),
  ).toBeInTheDocument();
  expect(screen.queryByText(/more rows exist/)).toBeNull();
});
it("shows a long past 2^53 with its own digits (WEB-4)", async () => {
  const body =
    '{"table":"trades","tier":"rdb","row_count":1,"truncated":false,' +
    '"rows":[{"seq":1789516800123456789}],"poll_seconds":10,"limit":100,' +
    '"columns":[{"name":"seq","type":"long","filterable":true,"decimals":null}]}';
  mockApi((path) =>
    path === "/catalog"
      ? ok({
          tables: [
            {
              name: "trades",
              description: "",
              columns: [
                {
                  name: "seq",
                  type: "long",
                  filterable: true,
                  decimals: null,
                },
              ],
            },
          ],
          operators: ["eq"],
          max_rows: 10000,
        })
      : new Response(body, { status: 200 }),
  );
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Desk/ }));
  expect(await screen.findByText("1789516800123456789")).toBeInTheDocument();
  expect(screen.queryByText("1789516800123456800")).toBeNull();
});
it("shows a long past 2^53 inside a list cell bare, not quoted (WEB-4)", async () => {
  const body =
    '{"table":"trades","tier":"rdb","row_count":1,"truncated":false,' +
    '"rows":[{"seq":[1789516800123456789,5]}],"poll_seconds":10,"limit":100,' +
    '"columns":[{"name":"seq","type":"long","filterable":true,"decimals":null}]}';
  mockApi((path) =>
    path === "/catalog"
      ? ok({
          tables: [
            {
              name: "trades",
              description: "",
              columns: [
                {
                  name: "seq",
                  type: "long",
                  filterable: true,
                  decimals: null,
                },
              ],
            },
          ],
          operators: ["eq"],
          max_rows: 10000,
        })
      : new Response(body, { status: 200 }),
  );
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Desk/ }));
  expect(
    await screen.findByText("[1789516800123456789,5]"),
  ).toBeInTheDocument();
  expect(screen.queryByText('["1789516800123456789",5]')).toBeNull();
});

it("keeps a digit string in a text list cell quoted", async () => {
  const body =
    '{"table":"trades","tier":"rdb","row_count":1,"truncated":false,' +
    '"rows":[{"seq":["12345678901234567890","AB"]}],"poll_seconds":10,"limit":100,' +
    '"columns":[{"name":"seq","type":"string","filterable":true,"decimals":null}]}';
  mockApi((path) =>
    path === "/catalog"
      ? ok({
          tables: [
            {
              name: "trades",
              description: "",
              columns: [
                {
                  name: "seq",
                  type: "string",
                  filterable: true,
                  decimals: null,
                },
              ],
            },
          ],
          operators: ["eq"],
          max_rows: 10000,
        })
      : new Response(body, { status: 200 }),
  );
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Desk/ }));
  expect(
    await screen.findByText('["12345678901234567890","AB"]'),
  ).toBeInTheDocument();
});
