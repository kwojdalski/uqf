import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import App from "./App";
import type {
  Services,
  TunnelCheck,
  TunnelMapping,
  TunnelPlan,
} from "./api/services";
import {
  connectionText,
  FleetConnections,
  localPortRemedy,
  mappingMarks,
} from "./TunnelPanel";

const ok = (body: unknown) => ({ ok: true, json: async () => body });
const SERVICES: Services = {
  targets: [
    {
      target: "prod",
      ssh: "ops@prod.example",
      dest: "/srv/uqf",
      remote_user: null,
      environment: null,
      labels: {},
      inspection: false,
      last_deployed: null,
    },
  ],
  source: "/repo/deploy_targets.toml",
  declared: true,
  invalid: null,
  writes_enabled: true,
  poll_seconds: 30,
};
function mapping(over: Partial<TunnelMapping> = {}): TunnelMapping {
  return {
    process: "rdb1",
    proctype: "rdb",
    remote_host: "prod.example",
    remote_port: 6002,
    local_host: "127.0.0.1",
    local_port: 16002,
    production_endpoint: "prod.example:6002",
    local_endpoint: "127.0.0.1:16002",
    query_command: "uqs query --tunnel prod rdb1",
    state: "verified",
    last_success: {
      at: "2026-11-04T12:00:00+00:00",
      reported_process: "rdb1",
      remote_port: 6002,
      local_port: 16002,
      release: "r9",
    },
    listening: true,
    ...over,
  };
}
const PLAN: TunnelPlan = {
  target: "prod",
  ssh: "ops@prod.example",
  release: null,
  mappings: [
    mapping(),
    mapping({
      process: "hdb1",
      proctype: "hdb",
      remote_port: 6003,
      local_port: 16003,
      production_endpoint: "prod.example:6003",
      local_endpoint: "127.0.0.1:16003",
      query_command: "uqs query --tunnel prod hdb1",
      state: "stale",
      listening: false,
    }),
  ],
  launch_argv: ["ssh", "-N", "ops@prod.example"],
  launch_command:
    "ssh -o BatchMode=yes -N -L 127.0.0.1:16002:127.0.0.1:6002 ops@prod.example",
  available: ["gateway1"],
};
const CHECK: TunnelCheck = {
  ok: false,
  target: "prod",
  ssh: "ops@prod.example",
  release: "r9",
  checked_at: "2026-11-04T12:30:00+00:00",
  category: null,
  error: null,
  launch_command: PLAN.launch_command,
  endpoints: [
    {
      process: "rdb1",
      proctype: "rdb",
      production_endpoint: "prod.example:6002",
      local_endpoint: "127.0.0.1:16002",
      remote_port: 6002,
      local_port: 16002,
      category: null,
      error: null,
      layers: { ssh: "ok", destination: "ok" },
      connected: true,
      reported_process: "rdb1",
      gateway_servers: null,
      last_success: null,
    },
    {
      process: "hdb1",
      proctype: "hdb",
      production_endpoint: "prod.example:6003",
      local_endpoint: "127.0.0.1:16003",
      remote_port: 6003,
      local_port: 16003,
      category: "auth_refused",
      error: "hdb1 refused the q login: Wrong credential.",
      layers: { ssh: "ok", destination: "ok", auth: "failed" },
      connected: false,
      reported_process: null,
      gateway_servers: null,
      last_success: null,
    },
  ],
  categories: { auth_refused: "the process refused the q login" },
};

let writeText: ReturnType<typeof vi.fn>;
beforeEach(() => {
  writeText = vi.fn(async () => {});
  Object.defineProperty(navigator, "clipboard", {
    value: { writeText },
    configurable: true,
  });
});
afterEach(() => vi.unstubAllGlobals());

function mockApi() {
  const fetcher = vi.fn(async (path: string) =>
    path === "/services"
      ? ok(SERVICES)
      : path.startsWith("/services/prod/tunnel/check")
        ? ok(CHECK)
        : path.startsWith("/services/prod/tunnel")
          ? ok(PLAN)
          : path === "/health"
            ? ok({ ok: true, gateway: "up", poll_seconds: 5 })
            : ok({ writes_enabled: false, poll_seconds: 5 }),
  );
  vi.stubGlobal("fetch", fetcher);
  return fetcher;
}
async function openTunnel() {
  render(<App />);
  fireEvent.click(screen.getByRole("button", { name: /Services/ }));
  fireEvent.click(await screen.findByRole("button", { name: "Tunnel prod" }));
  await screen.findByText("Tunnel to prod");
}

it("shows uqs's mappings: production and local endpoints together, marked", async () => {
  mockApi();
  await openTunnel();
  expect(await screen.findByText("prod.example:6002")).toBeInTheDocument();
  expect(screen.getByText("127.0.0.1:16002")).toBeInTheDocument();
  expect(screen.getByText("stale")).toBeInTheDocument();
  expect(screen.getByText("disconnected")).toBeInTheDocument();
  expect(screen.getByText(PLAN.launch_command)).toBeInTheDocument();
  // a declared process the plan did not select can be added
  expect(screen.getByLabelText("gateway1")).not.toBeChecked();
});

it("copies the local endpoint, the details and the launch command as uqs gave them", async () => {
  mockApi();
  await openTunnel();
  fireEvent.click(
    await screen.findByRole("button", { name: "Copy rdb1 endpoint" }),
  );
  await waitFor(() =>
    expect(writeText).toHaveBeenCalledWith("127.0.0.1:16002"),
  );
  fireEvent.click(screen.getByRole("button", { name: "Copy hdb1 details" }));
  await waitFor(() =>
    expect(writeText).toHaveBeenLastCalledWith(
      expect.stringContaining("hdb1 (hdb) [stale, disconnected]"),
    ),
  );
  fireEvent.click(screen.getByRole("button", { name: "Copy launch command" }));
  await waitFor(() =>
    expect(writeText).toHaveBeenLastCalledWith(PLAN.launch_command),
  );
});

it("asks uqs for another selection rather than editing the plan itself", async () => {
  const fetcher = mockApi();
  await openTunnel();
  fireEvent.click(await screen.findByLabelText("gateway1"));
  await waitFor(() =>
    expect(fetcher).toHaveBeenCalledWith(
      "/services/prod/tunnel?process=gateway1&process=hdb1&process=rdb1",
      expect.anything(),
    ),
  );
});

it("a refused selection keeps the checkboxes, and Refresh goes back to the plan (WEB3-6)", async () => {
  const planned = mockApi();
  const refused = {
    ok: false,
    status: 422,
    json: async () => ({
      error: "TunnelPlanRefused",
      detail: "gateway1 and rdb1 would both forward local port 16002",
      transient: false,
    }),
  };
  const fetcher = vi.fn(async (path: string) =>
    path.includes("gateway1") ? refused : planned(path),
  );
  vi.stubGlobal("fetch", fetcher);
  await openTunnel();
  fireEvent.click(await screen.findByLabelText("gateway1"));
  expect(await screen.findByText(/would both forward/)).toBeInTheDocument();
  // the last plan's checkboxes stay, so the selection can be changed back
  expect(screen.getByLabelText("gateway1")).not.toBeChecked();
  expect(screen.getByLabelText("rdb1")).toBeChecked();
  fetcher.mockClear();
  fireEvent.click(screen.getByRole("button", { name: "Refresh plan" }));
  await waitFor(() =>
    expect(fetcher).toHaveBeenCalledWith(
      "/services/prod/tunnel?process=hdb1&process=rdb1",
      expect.anything(),
    ),
  );
  expect(fetcher).not.toHaveBeenCalledWith(
    expect.stringContaining("gateway1"),
    expect.anything(),
  );
  await waitFor(() =>
    expect(screen.queryByText(/would both forward/)).not.toBeInTheDocument(),
  );
});

it("shows each endpoint's diagnostic, healthy beside failed", async () => {
  mockApi();
  await openTunnel();
  fireEvent.click(
    await screen.findByRole("button", { name: "Check connections" }),
  );
  expect(
    await screen.findByText("hdb1 refused the q login: Wrong credential."),
  ).toBeInTheDocument();
  expect(screen.getByText("auth_refused")).toBeInTheDocument();
  expect(screen.getByText("connected")).toBeInTheDocument();
});

it("a refusal naming local or offset gives the uqs command that takes them (WEB3-7)", async () => {
  const planned = mockApi();
  const refused = {
    ok: false,
    status: 422,
    json: async () => ({
      error: "TunnelPlanRefused",
      detail:
        "rdb1 and gateway1 would both use local port 16002 - give one another with local=PROC:PORT",
      transient: false,
    }),
  };
  const fetcher = vi.fn(async (path: string) =>
    path.includes("gateway1") ? refused : planned(path),
  );
  vi.stubGlobal("fetch", fetcher);
  await openTunnel();
  fireEvent.click(await screen.findByLabelText("gateway1"));
  expect(
    await screen.findByText(
      /uqs target tunnel plan prod --local PROC:PORT \(or --local-offset N\)/,
    ),
  ).toBeInTheDocument();
});

it("adds the uqs remedy only to refusals that name local or offset", () => {
  expect(
    localPortRemedy("prod", "give a smaller offset, or local=rdb1:PORT"),
  ).toContain("uqs target tunnel plan prod --local PROC:PORT");
  expect(
    localPortRemedy(
      "prod",
      "gateway1 and rdb1 would both forward local port 16002",
    ),
  ).toBeNull();
  expect(localPortRemedy("prod", null)).toBeNull();
});

it("marks a mapping by uqs's state and whether its port answers now", () => {
  expect(
    mappingMarks(mapping({ state: "unverified", listening: false })),
  ).toEqual(["unverified", "disconnected"]);
  const text = connectionText(mapping());
  expect(text).toContain("production: prod.example:6002");
  expect(text).toContain("local: 127.0.0.1:16002");
  expect(text).toContain("query: uqs query --tunnel prod rdb1");
  expect(text).not.toMatch(/pass|admin/i);
});

it("offers the Fleet view the same connection details for a chosen target", async () => {
  mockApi();
  render(<FleetConnections />);
  const select = await screen.findByLabelText(/Deployment target/);
  fireEvent.change(select, { target: { value: "prod" } });
  fireEvent.click(
    await screen.findByRole("button", { name: "Copy rdb1 details" }),
  );
  await waitFor(() =>
    expect(writeText).toHaveBeenCalledWith(
      expect.stringContaining("rdb1 (rdb) [verified, listening]"),
    ),
  );
});

it("choosing no target clears the previous target's connection rows (#2070)", async () => {
  mockApi();
  render(<FleetConnections />);
  const select = await screen.findByLabelText(/Deployment target/);
  fireEvent.change(select, { target: { value: "prod" } });
  await screen.findByRole("button", { name: "Copy rdb1 details" });
  fireEvent.change(select, { target: { value: "" } });
  expect(screen.queryByText("127.0.0.1:16002")).toBeNull();
  expect(
    screen.queryByRole("button", { name: "Copy rdb1 details" }),
  ).toBeNull();
});

it("a check result does not outlive a change of the selection it checked (#2070)", async () => {
  mockApi();
  await openTunnel();
  fireEvent.click(
    await screen.findByRole("button", { name: "Check connections" }),
  );
  await screen.findByText(/hdb1 refused the q login/);
  fireEvent.click(screen.getByRole("checkbox", { name: "hdb1" }));
  await waitFor(() => expect(screen.queryByText("Loading plan…")).toBeNull());
  expect(screen.queryByText(/hdb1 refused the q login/)).toBeNull();
});

it("a check still in flight when the selection changes cannot land on the new one (#2070)", async () => {
  const fetcher = mockApi();
  const base = fetcher.getMockImplementation()!;
  let release!: () => void;
  const held = new Promise<void>((resolve) => (release = resolve));
  fetcher.mockImplementation(async (path: string) =>
    path.startsWith("/services/prod/tunnel/check")
      ? held.then(() => ok(CHECK)) // ignores the abort: the response still arrives
      : base(path),
  );
  await openTunnel();
  fireEvent.click(
    await screen.findByRole("button", { name: "Check connections" }),
  );
  await screen.findByRole("button", { name: "Checking…" });
  fireEvent.click(screen.getByRole("checkbox", { name: "hdb1" }));
  await waitFor(() => expect(screen.queryByText("Loading plan…")).toBeNull());
  // the new selection was never checked, so its button is not busy
  expect(
    screen.getByRole("button", { name: "Check connections" }),
  ).toBeEnabled();
  const before = fetcher.mock.calls.length;
  release();
  await new Promise((resolve) => setTimeout(resolve, 20));
  expect(screen.queryByText(/hdb1 refused the q login/)).toBeNull();
  expect(screen.queryByText(/^Checked /)).toBeNull();
  // nor does the stale result re-ask the plan
  expect(fetcher.mock.calls.length).toBe(before);
});
