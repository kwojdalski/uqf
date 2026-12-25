import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { expect, it, vi } from "vitest";
import { TunnelPanel } from "./TunnelPanel";
const m = (p: string) => ({
  process: p,
  proctype: p.slice(0, 3),
  remote_host: "h",
  remote_port: 1,
  local_host: "127.0.0.1",
  local_port: 2,
  production_endpoint: "h:1",
  local_endpoint: "127.0.0.1:2",
  query_command: "q",
  state: "stale",
  last_success: null,
  listening: false,
});
const all = ["gateway1", "hdb1", "rdb1"];
it("a check aborted by a selection change does not stay loading when that selection is chosen again", async () => {
  const calls: string[] = [];
  vi.stubGlobal(
    "fetch",
    vi.fn((url: string, init: RequestInit) => {
      calls.push(String(url));
      const q = new URL(String(url), "http://x").searchParams.getAll("process");
      if (String(url).includes("/check"))
        return new Promise((_, rej) =>
          init.signal!.addEventListener("abort", () =>
            rej(new DOMException("a", "AbortError")),
          ),
        ); // slow ssh
      const sel = q.length ? q : ["rdb1", "hdb1"];
      return Promise.resolve({
        ok: true,
        json: async () => ({
          target: "prod",
          ssh: "s",
          release: null,
          mappings: sel.map(m),
          launch_argv: [],
          launch_command: "ssh",
          available: all.filter((a) => !sel.includes(a)),
        }),
      });
    }),
  );
  render(<TunnelPanel target="prod" onClose={() => {}} />);
  const box = (n: string) =>
    screen.getByRole("checkbox", { name: n }) as HTMLInputElement;
  const ready = (n: string, v: boolean) =>
    waitFor(() => {
      expect(box(n).checked).toBe(v);
      expect(box(n).disabled).toBe(false);
    });
  await ready("rdb1", true);
  fireEvent.click(box("gateway1"));
  await ready("gateway1", true);
  fireEvent.click(screen.getByRole("button", { name: "Check connections" }));
  await screen.findByRole("button", { name: "Checking…" });
  fireEvent.click(box("hdb1"));
  await ready("hdb1", false);
  expect(
    screen.getByRole("button", { name: "Check connections" }),
  ).toBeEnabled();
  fireEvent.click(box("hdb1"));
  await ready("hdb1", true);
  const button = screen.getByRole("button", { name: "Check connections" });
  expect(button).toBeEnabled();
  expect(calls.filter((c) => c.includes("check"))).toHaveLength(1);
});
