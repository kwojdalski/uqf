import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, expect, it, vi } from "vitest";
import App from "./App";
import type { Capabilities, Inspection } from "./api/access";
import { writeToken } from "./api/client";
import { configureActivity, queuedActivity, record } from "./activity";
import { CapabilitiesProvider, inspectionRefusal } from "./capabilities";
import { FileDelete } from "./FileDelete";
import { UploadPanel } from "./UploadPanel";

const ok = (body: unknown) => ({ ok: true, json: async () => body });

const NO_INSPECTION: Inspection = {
  active: false,
  targets: [],
  q_login: "service",
  registry_error: null,
};

function capabilities(
  user: string,
  groups: string[],
  granted: [string, "read" | "write"][],
  inspection: Inspection = NO_INSPECTION,
): Capabilities {
  return {
    user,
    authenticated: true,
    groups,
    capabilities: granted.map(([feature, action]) => ({ feature, action })),
    features: {},
    poll_seconds: 60,
    inspection,
  };
}

/** Two groups with different views, as the server's policy would grant. */
const VIEWER = capabilities(
  "bob",
  ["viewers"],
  [
    ["desk", "read"],
    ["coverage", "read"],
  ],
);
const OPERATOR = capabilities(
  "carol",
  ["operators"],
  [
    ["control", "read"],
    ["fleet", "read"],
  ],
);

function serve(me: unknown) {
  vi.stubGlobal(
    "fetch",
    vi.fn(async (path: string) => {
      if (path === "/health")
        return ok({ ok: true, gateway: "up", poll_seconds: 5 });
      if (path === "/me/capabilities") return ok(me);
      if (path === "/control")
        return ok({
          writes_enabled: true,
          lifecycle_actions: ["start", "stop", "restart"],
          settable_fields: [],
          processes: [],
          poll_seconds: 5,
        });
      return ok({ poll_seconds: 60, rows: [] });
    }),
  );
}

function navNames(): string[] {
  const nav = screen.getByRole("navigation", { name: "Workspace views" });
  return Array.from(nav.querySelectorAll("button")).map(
    (b) => b.textContent?.replace(/^\d+/, "") ?? "",
  );
}

afterEach(() => {
  vi.unstubAllGlobals();
  configureActivity({ transport: async () => {} });
});

it("shows a viewer only the views their group may read", async () => {
  serve(VIEWER);
  render(<App />);
  await waitFor(() => expect(navNames()).toEqual(["Coverage", "Desk"]));
  expect(screen.getByText(/Signed in as bob/)).toBeInTheDocument();
});

it("shows an operator a different set, starting on one they may read", async () => {
  serve(OPERATOR);
  render(<App />);
  await waitFor(() => expect(navNames()).toEqual(["Fleet", "Control"]));
  // Coverage, the default view, is not theirs: the first view that is shows.
  expect(screen.getByRole("heading", { level: 1 })).toHaveTextContent("Fleet");
});

it("says changes are not part of a caller's access without control:write", async () => {
  serve(OPERATOR);
  render(<App />);
  await waitFor(() => expect(navNames()).toContain("Control"));
  fireEvent.click(screen.getByRole("button", { name: /Control/ }));
  expect(
    await screen.findByText("Changes are not part of your access"),
  ).toBeInTheDocument();
  expect(
    screen.queryByRole("button", { name: /restart/i }),
  ).not.toBeInTheDocument();
});

it("shows every view when the server's answer is not a policy", async () => {
  serve({ unexpected: true });
  render(<App />);
  await waitFor(() => expect(navNames()).toHaveLength(13));
  expect(screen.getByText(/Local session/)).toBeInTheDocument();
});

it("says so when the policy grants no view at all", async () => {
  serve(capabilities("eve", [], []));
  render(<App />);
  expect(
    await screen.findByText(/Your access includes none of these views/),
  ).toBeInTheDocument();
});

it("records no activity for a caller without activity:write", async () => {
  configureActivity({ transport: async () => {}, flushDelayMs: 60_000 });
  serve(VIEWER);
  render(<App />);
  await waitFor(() => expect(navNames()).toEqual(["Coverage", "Desk"]));
  expect(record("navigate", "view.open", { subject: "Desk" })).toBeNull();
  expect(queuedActivity()).toEqual([]);
});

/** What the server says under inspection mode for the whole frontend: reads
 *  only, the browser's own history excepted (#2032). */
const INSPECTOR = capabilities(
  "dave",
  ["operators"],
  [
    ["control", "read"],
    ["fleet", "read"],
    ["activity", "write"],
  ],
  {
    active: true,
    targets: ["prod"],
    q_login: "inspection",
    registry_error: null,
  },
);

it("shows the inspection-mode banner the server reports", async () => {
  serve(INSPECTOR);
  render(<App />);
  const banner = await screen.findByRole("status", { name: "Inspection mode" });
  expect(banner).toHaveTextContent(/refuses every change from this frontend/);
  expect(banner).toHaveTextContent(/restricted q login/);
  expect(document.querySelector("aside .sidebar-note")?.textContent).toMatch(
    /Inspection mode/,
  );
});

it("never says the ssh tunnel is what makes it read-only", async () => {
  serve(INSPECTOR);
  render(<App />);
  const banner = await screen.findByRole("status", { name: "Inspection mode" });
  const text = banner.textContent ?? "";
  expect(text).toMatch(
    /not by the ssh\s+tunnel: ssh access to the server is not read-only/,
  );
  expect(text).not.toMatch(
    /(tunnel|ssh|forwarding)[^.]* (is|are|provides?) read-only/i,
  );
});

it("names the targets in inspection mode when only they are", async () => {
  serve(
    capabilities("dave", [], [["coverage", "read"]], {
      active: false,
      targets: ["prod", "prod-b"],
      q_login: "service",
      registry_error: null,
    }),
  );
  render(<App />);
  const banner = await screen.findByRole("status", { name: "Inspection mode" });
  expect(banner).toHaveTextContent(/every change to targets prod, prod-b/);
});

it("shows no banner when nothing is in inspection mode", async () => {
  serve(VIEWER);
  render(<App />);
  await waitFor(() => expect(navNames()).toEqual(["Coverage", "Desk"]));
  expect(
    screen.queryByRole("status", { name: "Inspection mode" }),
  ).not.toBeInTheDocument();
});

it("says inspection mode, not missing access, on the Control view", async () => {
  serve(INSPECTOR);
  render(<App />);
  await waitFor(() => expect(navNames()).toContain("Control"));
  fireEvent.click(screen.getByRole("button", { name: /Control/ }));
  expect(
    await screen.findByRole("heading", { name: "Inspection mode" }),
  ).toBeInTheDocument();
  expect(
    screen.queryByText("Changes are not part of your access"),
  ).not.toBeInTheDocument();
});

it("offers the write token on the Services view in inspection mode, where target reads still need it (#3186)", async () => {
  // Inspection mode grants no control:write or settings:write, so neither of
  // those views offers the field - yet browsing a target is a read the
  // server holds to the token. The Services view must take it.
  writeToken.set("");
  const fetcher = vi.fn(async (path: string, _options?: RequestInit) => {
    if (path === "/health")
      return ok({ ok: true, gateway: "up", poll_seconds: 5 });
    if (path === "/me/capabilities")
      return ok(
        capabilities("dave", ["operators"], [["services", "read"]], {
          ...NO_INSPECTION,
          active: true,
          q_login: "inspection",
        }),
      );
    if (path === "/services")
      return ok({
        targets: [
          {
            target: "box",
            ssh: "ops@box",
            dest: "/srv/uqf",
            remote_user: null,
            environment: null,
            labels: {},
            inspection: true,
            last_deployed: null,
          },
        ],
        source: "deploy_targets.toml",
        declared: true,
        invalid: null,
        writes_enabled: true,
        poll_seconds: 60,
      });
    if (path.startsWith("/services/box/files"))
      return ok({
        target: "box",
        dest: "/srv/uqf",
        path: "",
        parent: null,
        entries: [],
        total: 0,
        truncated: false,
        release: {
          current: null,
          release: null,
          report: null,
          report_error: null,
        },
      });
    if (path.startsWith("/services/box/config/pushes"))
      return ok({ target: "box", pushes: [], pruned: [] });
    return ok({ poll_seconds: 60, rows: [] });
  });
  vi.stubGlobal("fetch", fetcher);
  render(<App />);
  await waitFor(() => expect(navNames()).toEqual(["Services"]));
  const field = await screen.findByLabelText("Write token");
  fireEvent.change(field, { target: { value: "s3cret" } });
  fireEvent.click(screen.getByRole("button", { name: "Browse box" }));
  await waitFor(() =>
    expect(
      fetcher.mock.calls.find(([path]) =>
        path.startsWith("/services/box/files"),
      ),
    ).toBeTruthy(),
  );
  const [, options] = fetcher.mock.calls.find(([path]) =>
    path.startsWith("/services/box/files"),
  )!;
  expect((options!.headers as Record<string, string>).Authorization).toBe(
    "Bearer s3cret",
  );
  writeToken.set("");
});

it("says why each write is refused under inspection mode, whole or one target's (WEB-14)", () => {
  const target = { ...NO_INSPECTION, targets: ["prod-a"] };
  expect(inspectionRefusal(null, "prod-a")).toBe("");
  expect(inspectionRefusal(NO_INSPECTION, "prod-a")).toBe("");
  expect(inspectionRefusal(target, "prod-b")).toBe("");
  expect(inspectionRefusal(target)).toBe("");
  expect(inspectionRefusal(target, "prod-a")).toMatch(
    /prod-a is in inspection mode/,
  );
  expect(inspectionRefusal({ ...NO_INSPECTION, active: true })).toMatch(
    /refuses every change/,
  );
  expect(
    inspectionRefusal({ ...NO_INSPECTION, registry_error: "bad toml" }, "x"),
  ).toMatch(/registry cannot be read/);
});

it("disables an upload and a delete to a target in inspection mode, and says why (WEB-14)", async () => {
  serve(
    capabilities("dave", ["operators"], [["services", "write"]], {
      ...NO_INSPECTION,
      targets: ["prod-a"],
    }),
  );
  render(
    <CapabilitiesProvider>
      <UploadPanel
        target="prod-a"
        dest="/srv/uqf"
        directory="shared/config"
        onUploaded={() => {}}
      />
      <FileDelete
        target="prod-a"
        dest="/srv/uqf"
        paths={["shared/config/a.csv"]}
        disabled={false}
        onBusy={() => {}}
        onRefresh={async () => {}}
      />
    </CapabilitiesProvider>,
  );
  fireEvent.change(screen.getByLabelText(/Choose files/), {
    target: { files: [new File(["x"], "a.csv")] },
  });
  await waitFor(() =>
    expect(
      screen.getByRole("button", { name: "Upload 1 file…" }),
    ).toBeDisabled(),
  );
  expect(
    screen.getByRole("button", { name: "Delete selected (1)" }),
  ).toBeDisabled();
  expect(
    screen.getAllByText(/prod-a is in inspection mode/).length,
  ).toBeGreaterThanOrEqual(2);
});

it("disables an upload and a delete for a caller without services:write, and says why", async () => {
  serve(capabilities("bob", ["viewers"], [["services", "read"]]));
  render(
    <CapabilitiesProvider>
      <UploadPanel
        target="prod-a"
        dest="/srv/uqf"
        directory="shared/config"
        onUploaded={() => {}}
      />
      <FileDelete
        target="prod-a"
        dest="/srv/uqf"
        paths={["shared/config/a.csv"]}
        disabled={false}
        onBusy={() => {}}
        onRefresh={async () => {}}
      />
    </CapabilitiesProvider>,
  );
  fireEvent.change(screen.getByLabelText(/Choose files/), {
    target: { files: [new File(["x"], "a.csv")] },
  });
  await waitFor(() =>
    expect(
      screen.getByRole("button", { name: "Upload 1 file…" }),
    ).toBeDisabled(),
  );
  expect(
    screen.getByRole("button", { name: "Delete selected (1)" }),
  ).toBeDisabled();
  expect(
    screen.getAllByText(/does not include services:write/).length,
  ).toBeGreaterThanOrEqual(2);
});
