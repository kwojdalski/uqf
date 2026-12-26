/**
 * Target-aware workspaces (#2029): each request names this tab's workspace,
 * a switch aborts what is in flight and clears what was shown, every result
 * says where it came from, and an unavailable target is an error - never the
 * local stack's answer.
 */
import {
  act,
  fireEvent,
  render,
  renderHook,
  screen,
  waitFor,
} from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import App from "./App";
import { ApiError, request, writeToken } from "./api/client";
import { mockWholeApi } from "./testing/activityFixtures";
import { useResource } from "./useResource";
import {
  LOCAL,
  TARGET_HEADER,
  currentWorkspace,
  isNeutral,
  resetWorkspace,
  selectWorkspace,
} from "./workspace";
import { WorkspaceSelector } from "./WorkspaceSelector";
import { WriteTokenField } from "./WriteToken";

afterEach(() => {
  resetWorkspace();
  writeToken.set("");
});

function answer(body: unknown, status = 200, label?: string) {
  return {
    ok: status < 400,
    status,
    headers: new Headers(label ? { [TARGET_HEADER]: label } : {}),
    json: async () => body,
  };
}

/** The workspace header a fetch call carried. */
function named(call: unknown[]): string | undefined {
  const init = call[1] as RequestInit;
  return (init.headers as Record<string, string>)[TARGET_HEADER];
}

describe("the target travels with each request", () => {
  it("names local by default and the selected target after a switch", async () => {
    const fetcher = vi.fn(async () => answer({ ok: 1 }));
    vi.stubGlobal("fetch", fetcher);
    await request("/ops/queue", new AbortController().signal);
    selectWorkspace("prod-a");
    await request("/ops/queue", new AbortController().signal);
    expect(fetcher.mock.calls.map(named)).toEqual([LOCAL, "prod-a"]);
  });

  it("sends the write token with a target, and not with local (#2067)", async () => {
    writeToken.set("s3cret");
    const fetcher = vi.fn(async () => answer({ ok: 1 }));
    vi.stubGlobal("fetch", fetcher);
    await request("/query", new AbortController().signal, "{}");
    selectWorkspace("prod-a");
    await request("/query", new AbortController().signal, "{}");
    await request("/ops/queue", new AbortController().signal);
    const sent = fetcher.mock.calls.map(
      (call: unknown[]) =>
        ((call[1] as RequestInit).headers as Record<string, string>)
          .Authorization,
    );
    expect(sent).toEqual([undefined, "Bearer s3cret", "Bearer s3cret"]);
  });

  it("keeps the choice for this tab only, in sessionStorage", () => {
    selectWorkspace("prod-a");
    expect(sessionStorage.getItem("uqf.workspace")).toBe("prod-a");
    selectWorkspace(LOCAL);
    expect(sessionStorage.getItem("uqf.workspace")).toBeNull();
  });

  it("aborts a request still in flight when the workspace changes", async () => {
    let seen: AbortSignal | undefined;
    vi.stubGlobal(
      "fetch",
      vi.fn(
        (_path: string, init: RequestInit) =>
          new Promise((_resolve, reject) => {
            seen = init.signal!;
            init.signal!.addEventListener("abort", () =>
              reject(init.signal!.reason),
            );
          }),
      ),
    );
    const pending = request("/query", new AbortController().signal, "{}");
    selectWorkspace("prod-a");
    await expect(pending).rejects.toMatchObject({ name: "AbortError" });
    expect(seen?.aborted).toBe(true);
  });

  it("refuses an answer labelled for another workspace", async () => {
    selectWorkspace("prod-a");
    vi.stubGlobal(
      "fetch",
      vi.fn(async () => answer({ rows: [] }, 200, LOCAL)),
    );
    const failure = (await request(
      "/query",
      new AbortController().signal,
      "{}",
    ).catch((error: unknown) => error)) as ApiError;
    expect(failure).toBeInstanceOf(ApiError);
    expect(failure.message).toMatch(/came from local, not prod-a/);
  });
});

describe("views follow the workspace", () => {
  it("clears what was shown and labels the new result with its target", async () => {
    const fetcher = vi.fn(async (_path: string, init: RequestInit) => {
      const target = (init.headers as Record<string, string>)[TARGET_HEADER];
      return answer({ rows: [{ from: target }] }, 200, target);
    });
    vi.stubGlobal("fetch", fetcher);
    const { result } = renderHook(() =>
      useResource<{ rows: { from: string }[] }>("/ops/queue", undefined, false),
    );
    await waitFor(() => expect(result.current.data?.rows[0].from).toBe(LOCAL));
    expect(result.current.target).toBe(LOCAL);
    act(() => selectWorkspace("prod-a"));
    // the local rows are gone at once, not kept as a "last result"
    expect(result.current.data).toBeUndefined();
    await waitFor(() =>
      expect(result.current.data?.rows[0].from).toBe("prod-a"),
    );
    expect(result.current.target).toBe("prod-a");
  });

  it("shows an unavailable target as an error naming it, never local data", async () => {
    const fetcher = vi.fn(async (_path: string, init: RequestInit) => {
      const target = (init.headers as Record<string, string>)[TARGET_HEADER];
      if (target === "prod-a")
        return answer(
          {
            error: "TargetUnavailable",
            detail: "target prod-a is unavailable: ssh exit 255",
            transient: false,
          },
          502,
          "prod-a",
        );
      return answer({ rows: [{ from: "local" }] }, 200, target);
    });
    vi.stubGlobal("fetch", fetcher);
    const { result } = renderHook(() =>
      useResource<{ rows: { from: string }[] }>("/ops/queue", undefined, false),
    );
    await waitFor(() => expect(result.current.data).toBeDefined());
    act(() => selectWorkspace("prod-a"));
    await waitFor(() => expect(result.current.error).toBeDefined());
    expect(result.current.error?.message).toMatch(/prod-a is unavailable/);
    expect(result.current.data).toBeUndefined();
    expect(result.current.target).toBe("prod-a");
  });
});

describe("neutral routes read no stack (#3186)", () => {
  it("does not abort a neutral request in flight when the workspace changes", async () => {
    let finish!: (value: unknown) => void;
    let seen: AbortSignal | undefined;
    vi.stubGlobal(
      "fetch",
      vi.fn(
        (_path: string, init: RequestInit) =>
          new Promise((resolve) => {
            seen = init.signal!;
            finish = resolve;
          }),
      ),
    );
    const pending = request<{ ok: number }>(
      "/compare",
      new AbortController().signal,
      "{}",
    );
    selectWorkspace("prod-a");
    expect(seen?.aborted).toBe(false);
    finish(answer({ ok: 1 }));
    await expect(pending).resolves.toEqual({ ok: 1 });
  });

  it("keeps a neutral result across a switch and does not ask again - /compare is not re-run", async () => {
    const fetcher = vi.fn(async () => answer({ verdict: "equal" }));
    vi.stubGlobal("fetch", fetcher);
    const { result } = renderHook(() =>
      useResource<{ verdict: string }>("/compare", '{"left":"a"}', false),
    );
    await waitFor(() => expect(result.current.data?.verdict).toBe("equal"));
    act(() => selectWorkspace("prod-a"));
    expect(result.current.data?.verdict).toBe("equal");
    await new Promise((done) => setTimeout(done, 50));
    expect(fetcher).toHaveBeenCalledTimes(1);
  });

  it("names the routes workspaces.py names, and only those", () => {
    for (const path of [
      "/health",
      "/workspaces",
      "/charts",
      "/compare",
      "/services/box/files?path=x",
      "/activity?limit=5",
      "/me/capabilities",
      "/settings",
    ])
      expect(isNeutral(path), path).toBe(true);
    for (const path of ["/charts/markout", "/query", "/catalog", "/ops/queue"])
      expect(isNeutral(path), path).toBe(false);
  });
});

describe("the selector", () => {
  it("lists local and the registry's targets, and switches this tab", async () => {
    mockWholeApi();
    render(<WorkspaceSelector />);
    const select = await screen.findByRole("combobox");
    expect(select).toHaveAttribute("data-activity", "workspace.select");
    await screen.findByRole("option", { name: "prod-a" });
    expect(screen.getByText("direct")).toBeInTheDocument();
    expect(screen.getByText("read-write")).toBeInTheDocument();
    fireEvent.change(select, { target: { value: "prod-a" } });
    expect(currentWorkspace()).toBe("prod-a");
    expect(await screen.findByText("ssh tunnel")).toBeInTheDocument();
    expect(screen.getByText("read-only")).toBeInTheDocument();
    // "ssh tunnel" beside "read-only" must not read as a read-only tunnel
    // (#2032): the badge says what enforces it.
    expect(screen.getByText("read-only")).toHaveAttribute(
      "title",
      expect.stringMatching(/enforced by its API, not by the ssh tunnel/),
    );
  });

  it("says a target is unavailable, in its own words", async () => {
    selectWorkspace("prod-a");
    const whole = mockWholeApi();
    const fallback = whole.getMockImplementation()!;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (path: string) =>
        path === "/workspace"
          ? answer(
              {
                error: "TargetUnavailable",
                detail:
                  "target prod-a is unavailable: could not open an ssh tunnel",
                transient: false,
              },
              502,
              "prod-a",
            )
          : fallback(path),
      ),
    );
    render(<WorkspaceSelector />);
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "target prod-a is unavailable: could not open an ssh tunnel",
    );
    expect(screen.getByRole("status")).toHaveTextContent("Unavailable");
  });

  it("labels each view's result with the workspace it came from", async () => {
    mockWholeApi();
    render(<App />);
    fireEvent.click(await screen.findByRole("button", { name: /Queue/ }));
    expect(await screen.findAllByText("Local stack")).not.toHaveLength(0);
    act(() => selectWorkspace("prod-a"));
    expect(await screen.findAllByText("Target prod-a")).not.toHaveLength(0);
    expect(screen.queryByText("Local stack")).toBeNull();
  });

  it("points the Services reads at the selected target", async () => {
    const fetcher = mockWholeApi();
    selectWorkspace("prod-a");
    render(<App />);
    fireEvent.click(await screen.findByRole("button", { name: /Services/ }));
    // the target's files are browsed without picking it again
    await screen.findByRole("button", { name: "releases/" });
    expect(
      fetcher.mock.calls.some(([path]) =>
        String(path).startsWith("/services/prod-a/files"),
      ),
    ).toBe(true);
  });
});

describe("what reads the local stack only says so under a target", () => {
  it("labels the header's gateway as the local one under a target (WEB-3)", async () => {
    mockWholeApi();
    render(<App />);
    const status = await screen.findByText(/^Gateway/);
    expect(status).toBeInTheDocument();
    act(() => selectWorkspace("prod-a"));
    expect(await screen.findByText(/^Local gateway/)).toBeInTheDocument();
  });

  it("keeps the server's writes state in the sidebar under a target", async () => {
    // /control is local-only, so under a target it answered 409 and the sidebar
    // said "Read-only access" on a server with writes on
    const whole = mockWholeApi();
    const fallback = whole.getMockImplementation()!;
    vi.stubGlobal(
      "fetch",
      vi.fn(async (path: string, init: RequestInit) =>
        path === "/control" && named([path, init]) !== LOCAL
          ? answer(
              { error: "TargetNotScoped", detail: "x", transient: false },
              409,
            )
          : fallback(path),
      ),
    );
    render(<App />);
    expect(await screen.findByText(/Writes enabled/)).toBeInTheDocument();
    act(() => selectWorkspace("prod-a"));
    await screen.findByText(/^Local gateway/);
    await waitFor(() =>
      expect(document.querySelector(".sidebar-note")).toHaveTextContent(
        "Writes enabled",
      ),
    );
  });

  it("does not retry Control's 409 under a target, and says to switch (WEB-18)", async () => {
    vi.useFakeTimers({ shouldAdvanceTime: true });
    try {
      selectWorkspace("prod-a");
      const whole = mockWholeApi();
      const fallback = whole.getMockImplementation()!;
      const fetcher = vi.fn(async (path: string) =>
        path === "/control"
          ? answer(
              {
                error: "TargetNotScoped",
                detail:
                  "GET /control reads this server's own stack only, so it is not available in workspace prod-a - switch to local for it",
                transient: false,
              },
              409,
            )
          : fallback(path),
      );
      vi.stubGlobal("fetch", fetcher);
      render(<App />);
      fireEvent.click(await screen.findByRole("button", { name: /Control/ }));
      expect(
        await screen.findByText(/reads this server's own stack only/),
      ).toBeInTheDocument();
      const asked = () =>
        fetcher.mock.calls.filter(([path]) => path === "/control").length;
      const before = asked();
      await act(async () => {
        await vi.advanceTimersByTimeAsync(16_000);
      });
      expect(asked()).toBe(before);
      expect(
        screen.getByText(/Not retried: switch to the local workspace/),
      ).toBeInTheDocument();
    } finally {
      vi.useRealTimers();
    }
  });
});

describe("the header's probe recovers by itself", () => {
  const CONNECTED = {
    target: "prod-a",
    connection: "ssh tunnel",
    access: "read-only",
    ssh: "d@p",
    endpoints: [],
    poll_seconds: 40,
  };
  /** /workspace answered by `reply`, called with the credential sent. */
  function probes(reply: (auth?: string) => ReturnType<typeof answer>) {
    const sent: (string | undefined)[] = [];
    vi.stubGlobal(
      "fetch",
      vi.fn(async (path: string, init: RequestInit) => {
        if (path !== "/workspace") return answer({ workspaces: [] });
        const auth = (init.headers as Record<string, string>).Authorization;
        sent.push(auth);
        return reply(auth);
      }),
    );
    return sent;
  }
  const pass = (ms: number) =>
    act(async () => {
      await vi.advanceTimersByTimeAsync(ms);
    });
  const badge = () => screen.getAllByRole("status")[0];

  beforeEach(() => void vi.useFakeTimers());
  afterEach(() => void vi.useRealTimers());

  it("probes again at once for a new token, not once per key", async () => {
    const sent = probes((auth) =>
      auth === "Bearer tok"
        ? answer(CONNECTED, 200, "prod-a")
        : answer({ error: "WriteTokenRequired", detail: "needs it" }, 401),
    );
    selectWorkspace("prod-a");
    render(
      <>
        <WorkspaceSelector />
        <WriteTokenField activity="services.token" purpose="x" />
      </>,
    );
    await pass(0);
    expect(badge()).toHaveTextContent("Unavailable");
    for (const value of ["t", "to", "tok"])
      fireEvent.change(screen.getByLabelText("Write token"), {
        target: { value },
      });
    await pass(1000);
    expect(badge()).toHaveTextContent("Connected");
    expect(sent).toEqual([undefined, "Bearer tok"]);
  });

  it("asks again at the server's cadence after a 502, and no sooner", async () => {
    let down = false;
    const sent = probes(() =>
      down
        ? answer(
            {
              error: "TargetUnavailable",
              detail: "no tunnel",
              transient: false,
            },
            502,
          )
        : answer(CONNECTED, 200, "prod-a"),
    );
    selectWorkspace("prod-a");
    render(<WorkspaceSelector />);
    await pass(0);
    down = true;
    await pass(40_000);
    expect(badge()).toHaveTextContent("Unavailable");
    await pass(40_000);
    expect(sent).toHaveLength(3); // still down: asked again, once
    down = false;
    await pass(39_000);
    expect(sent).toHaveLength(3);
    await pass(1_000);
    expect(badge()).toHaveTextContent("Connected");
  });
});
