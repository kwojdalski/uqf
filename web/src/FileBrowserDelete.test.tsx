import {
  act,
  fireEvent,
  render,
  screen,
  waitFor,
} from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { expect, it, vi } from "vitest";
import type { HistoryOps } from "./api/config_push";
import { FileBrowser } from "./FileBrowser";

const listing = {
  target: "box",
  dest: "/srv/uqf",
  path: "",
  parent: null,
  entries: [
    {
      name: "config.csv",
      kind: "file",
      size: 10,
      mtime: null,
      blocked: false,
      reason: null,
    },
  ],
  total: 1,
  truncated: false,
  release: { current: null, release: null, report: null, report_error: null },
};
const ok = (body: unknown) => ({ ok: true, json: async () => body });

it("locks selection during deletion and preserves outcomes when refresh fails", async () => {
  const user = userEvent.setup();
  let finish!: (value: unknown) => void;
  let reads = 0;
  const fetcher = vi.fn((_url: string, options: RequestInit) => {
    if (options.method === "DELETE")
      return new Promise((resolve) => {
        finish = resolve;
      });
    if (++reads === 1) return Promise.resolve(ok(listing));
    return Promise.reject(new Error("refresh lost"));
  });
  vi.stubGlobal("fetch", fetcher);
  vi.stubGlobal("confirm", () => true);
  render(<FileBrowser target="box" onClose={vi.fn()} />);
  await user.click(await screen.findByLabelText("Select config.csv"));
  await user.click(screen.getByRole("button", { name: "Delete selected (1)" }));
  expect(screen.getByLabelText("Select config.csv")).toBeDisabled();
  expect(screen.getByRole("button", { name: "Refresh" })).toBeDisabled();
  finish(
    ok({
      target: "box",
      dest: "/srv/uqf",
      results: [{ path: "config.csv", outcome: "succeeded", error: null }],
    }),
  );
  await waitFor(() =>
    expect(
      screen.getByText(/refreshing the listing failed/),
    ).toBeInTheDocument(),
  );
  expect(
    screen.getByRole("list", { name: "Deletion results" }),
  ).toHaveTextContent('"config.csv": Deleted');
  expect(screen.getByLabelText("Select config.csv")).toBeDisabled();
  expect(
    fetcher.mock.calls.filter(([, options]) => options.method === "DELETE"),
  ).toHaveLength(1);
});

it("keeps the listing a delete fetched when an older one lands after it", async () => {
  const entry = (name: string) => ({ ...listing.entries[0], name });
  const at = (names: string[]) =>
    ok({ ...listing, path: "shared/config", entries: names.map(entry) });
  const reads: ((value: unknown) => void)[] = [];
  let deleted!: (value: unknown) => void;
  vi.stubGlobal("confirm", () => true);
  vi.stubGlobal(
    "fetch",
    vi.fn((url: string, options: RequestInit) => {
      if (options.method === "DELETE")
        return new Promise((resolve) => (deleted = resolve));
      if (!url.includes("config"))
        return Promise.resolve(
          ok({
            ...listing,
            entries: [{ ...entry("shared/config"), kind: "dir" }],
          }),
        );
      return new Promise((resolve) => reads.push(resolve));
    }),
  );
  let uploaded!: (value: never) => void;
  render(
    <FileBrowser
      target="box"
      onClose={vi.fn()}
      uploader={() => new Promise((resolve) => (uploaded = resolve))}
      pushes={{
        open: async () => ({ push_id: "P", pruned: [] }) as never,
        close: async () => ({}) as never,
      }}
    />,
  );
  fireEvent.click(await screen.findByRole("button", { name: /shared/ }));
  await waitFor(() => expect(reads).toHaveLength(1));
  reads[0](at(["old.csv", "keep.csv"]));
  const box = await screen.findByLabelText("Select old.csv");
  // the table clears its selection in an effect after a new listing: let it run first
  await act(async () => {});
  fireEvent.click(box);
  await screen.findByRole("button", { name: "Delete selected (1)" });
  fireEvent.change(screen.getByLabelText(/Choose files/), {
    target: { files: [new File(["x"], "n.csv")] },
  });
  fireEvent.click(screen.getByRole("button", { name: "Upload 1 file…" }));
  fireEvent.click(screen.getByRole("button", { name: "Confirm upload" }));
  await waitFor(() => expect(uploaded).toBeDefined());
  fireEvent.click(screen.getByRole("button", { name: "Delete selected (1)" }));
  // the upload ends during the delete, and asks for a listing: the older one
  uploaded({ replaced: false } as never);
  await waitFor(() => expect(reads).toHaveLength(2));
  deleted(
    ok({
      target: "box",
      dest: "/srv/uqf",
      results: [
        { path: "shared/config/old.csv", outcome: "succeeded", error: null },
      ],
    }),
  );
  await waitFor(() => expect(reads).toHaveLength(3));
  reads[2](at(["keep.csv"]));
  await waitFor(() =>
    expect(screen.queryByLabelText("Select old.csv")).toBeNull(),
  );
  await act(async () => reads[1](at(["old.csv", "keep.csv"])));
  expect(screen.queryByLabelText("Select old.csv")).toBeNull();
  expect(screen.getByLabelText("Select keep.csv")).toBeInTheDocument();
});

it("shows a restore's outcome though the directory opened meanwhile did not list", async () => {
  const PUSH = "20261104T103442123Z-9aa36609";
  vi.stubGlobal(
    "fetch",
    vi.fn(async (url: string) =>
      url.includes("path=logs")
        ? {
            ok: false,
            status: 422,
            json: async () => ({ detail: "permission denied" }),
          }
        : ok({
            ...listing,
            entries: [{ ...listing.entries[0], name: "logs", kind: "dir" }],
          }),
    ),
  );
  let fail!: (error: Error) => void;
  const history = {
    list: async () => ({ pushes: [{ push_id: PUSH }], pruned: [] }),
    show: async () => ({ push: { push_id: PUSH, files: [], reported: [] } }),
    plan: async () => ({
      restores: PUSH,
      plan: [{ path: "shared/config/a", step: "write" }],
    }),
    restore: () => new Promise((_resolve, reject) => (fail = reject)),
  } as unknown as HistoryOps;
  render(<FileBrowser target="box" onClose={vi.fn()} history={history} />);
  for (const name of [
    "Show push history",
    `Show push ${PUSH}`,
    "Restore…",
    /Confirm restore/,
    "logs/",
  ])
    fireEvent.click(await screen.findByRole("button", { name }));
  await screen.findByText("permission denied");
  fail(new Error("no answer within 40s"));
  expect(await screen.findByText(/Restore outcome unknown/)).toBeVisible();
});
