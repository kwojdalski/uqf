import { useEffect, useRef, useState } from "react";
import { ApiError, request, writeToken } from "./api/client";
import {
  type Services,
  type TunnelCheck,
  type TunnelMapping,
  type TunnelPlan,
  tunnelPath,
} from "./api/services";
import { useWorkspaceTarget } from "./workspace";
import { useResource } from "./useResource";

/** GET one of a target's tunnel routes with the write token: each reaches
 *  the server over ssh with the API's key, as browsing files does. */
function fetchTunnel<T>(path: string, signal: AbortSignal): Promise<T> {
  const token = writeToken.get();
  return request<T>(
    path,
    signal,
    undefined,
    "GET",
    token ? `Bearer ${token}` : undefined,
  );
}

function failure(error: unknown): ApiError {
  return error instanceof ApiError ? error : new ApiError(String(error));
}

/** The remedy for a refusal that names the API's `local` or `offset`
 *  parameter (a local port out of range, or two mappings on one port), which
 *  this panel has no field for (WEB3-7). The panel stays a selection of
 *  processes: the override is uqs's own, so the remedy is the command that
 *  takes it. null when the message names neither. */
export function localPortRemedy(
  target: string,
  message: string | null | undefined,
): string | null {
  if (!message || !/\blocal=\S+:PORT\b|\boffset\b/.test(message)) return null;
  return (
    "This panel cannot set a local port or an offset. Plan the tunnel with " +
    `uqs instead: uqs target tunnel plan ${target} --local PROC:PORT ` +
    "(or --local-offset N)."
  );
}

function LocalPortRemedy({
  target,
  message,
}: {
  target: string;
  message: string | null | undefined;
}) {
  const remedy = localPortRemedy(target, message);
  return remedy ? <p>{remedy}</p> : null;
}

/** What a mapping is, in words: uqs's own state, and whether its local
 *  port answers now. A mapping is never "connected" on the plan's word. */
export function mappingMarks(mapping: TunnelMapping): string[] {
  return [mapping.state, mapping.listening ? "listening" : "disconnected"];
}

/** The text a copy puts on the clipboard: uqs's endpoints and command as
 *  they arrived, with the marks beside them. No credential is in any of it -
 *  the plan holds none. */
export function connectionText(mapping: TunnelMapping): string {
  return [
    `${mapping.process} (${mapping.proctype}) [${mappingMarks(mapping).join(", ")}]`,
    `production: ${mapping.production_endpoint}`,
    `local: ${mapping.local_endpoint}`,
    `query: ${mapping.query_command}`,
  ].join("\n");
}

function CopyButton({
  text,
  label,
  activity,
}: {
  text: string;
  label: string;
  activity: string;
}) {
  const [said, setSaid] = useState<string | null>(null);
  return (
    <>
      <button
        type="button"
        data-activity={activity}
        onClick={() => {
          const clipboard = navigator.clipboard;
          if (!clipboard) {
            setSaid("Clipboard unavailable - select the text instead.");
            return;
          }
          clipboard.writeText(text).then(
            () => setSaid("Copied."),
            () => setSaid("Copy failed - select the text instead."),
          );
        }}
      >
        {label}
      </button>
      {said && (
        <span role="status" className="note">
          {" "}
          {said}
        </span>
      )}
    </>
  );
}

function StateBadge({ value }: { value: string }) {
  return <span className={`badge ${value}`}>{value}</span>;
}

/** The process, its production endpoint and its local one together, with
 *  copy actions - for the Services panel and the Fleet view alike. */
export function ConnectionRows({ mappings }: { mappings: TunnelMapping[] }) {
  if (!mappings.length) return <p className="empty">Nothing to forward.</p>;
  return (
    <div className="table-scroll" tabIndex={0} aria-label="Connection details">
      <table>
        <thead>
          <tr>
            <th>process</th>
            <th>proctype</th>
            <th>production</th>
            <th>local</th>
            <th>state</th>
            <th>last success</th>
            <th>copy</th>
          </tr>
        </thead>
        <tbody>
          {mappings.map((mapping) => (
            <tr key={mapping.process}>
              <td>{mapping.process}</td>
              <td>{mapping.proctype}</td>
              <td>
                <code>{mapping.production_endpoint}</code>
              </td>
              <td>
                <code>{mapping.local_endpoint}</code>
              </td>
              <td>
                {mappingMarks(mapping).map((mark) => (
                  <StateBadge key={mark} value={mark} />
                ))}
              </td>
              <td>{mapping.last_success?.at ?? "never"}</td>
              <td>
                <CopyButton
                  activity="tunnel.copy-endpoint"
                  label={`Copy ${mapping.process} endpoint`}
                  text={mapping.local_endpoint}
                />
                <CopyButton
                  activity="tunnel.copy-details"
                  label={`Copy ${mapping.process} details`}
                  text={connectionText(mapping)}
                />
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function CheckResult({
  target,
  check,
}: {
  target: string;
  check: TunnelCheck;
}) {
  if (check.error)
    return (
      <div className="notice error" role="alert">
        <strong>Check failed: {check.category}</strong>
        <p>{check.error}</p>
        <LocalPortRemedy target={target} message={check.error} />
        {check.category && check.categories[check.category] && (
          <p>{check.categories[check.category]}</p>
        )}
      </div>
    );
  return (
    <>
      <p className="note">
        Checked {check.checked_at} against release {check.release ?? "unknown"}.
      </p>
      <div className="table-scroll" tabIndex={0} aria-label="Diagnostics">
        <table>
          <thead>
            <tr>
              <th>process</th>
              <th>category</th>
              <th>reported process</th>
              <th>layers</th>
              <th>last success</th>
              <th>error</th>
            </tr>
          </thead>
          <tbody>
            {check.endpoints.map((endpoint) => (
              <tr key={endpoint.process}>
                <td>{endpoint.process}</td>
                <td>
                  <StateBadge value={endpoint.category ?? "ok"} />
                  {endpoint.connected && <StateBadge value="connected" />}
                </td>
                <td>{endpoint.reported_process ?? "-"}</td>
                <td>
                  {Object.entries(endpoint.layers)
                    .map(([layer, state]) => `${layer} ${state}`)
                    .join(", ")}
                </td>
                <td>{endpoint.last_success?.at ?? "never"}</td>
                <td>
                  {endpoint.error ||
                    (endpoint.gateway_servers
                      ? `routes to ${endpoint.gateway_servers.join(", ")}`
                      : "")}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  );
}

/** A target's tunnel plan and its check (#2030, #2031). Everything shown is
 *  uqs's: the processes and ports come from the target's release, the
 *  local endpoints and the launch command from the plan, each diagnostic
 *  from the check. Nothing is polled - each is an ssh round trip. */
export function TunnelPanel({
  target,
  onClose,
}: {
  target: string;
  onClose: () => void;
}) {
  const [chosen, setChosen] = useState<string[]>([]);
  const [plan, setPlan] = useState<{
    data?: TunnelPlan;
    error?: ApiError;
    loading: boolean;
  }>({ loading: true });
  // A check belongs to the selection it ran for: it is shown only while that
  // selection is current, and one still in flight is aborted when it changes
  // (#2070).
  const selection = tunnelPath(target, chosen, true);
  const [check, setCheck] = useState<{
    data?: TunnelCheck;
    error?: ApiError;
    loading: boolean;
    selection?: string;
  }>({ loading: false });
  const current =
    check.selection === selection ? check : { loading: false as const };
  const checking = useRef<AbortController | null>(null);
  useEffect(
    () => () => {
      checking.current?.abort();
      checking.current = null;
      // an aborted check settles nothing: left recorded as loading, going back to
      // this selection would show "Checking…" with the button disabled for good
      setCheck((previous) =>
        previous.loading ? { loading: false } : previous,
      );
    },
    [selection],
  );
  const [revision, setRevision] = useState(0);

  useEffect(() => {
    const controller = new AbortController();
    let active = true;
    setPlan((previous) => ({ ...previous, loading: true }));
    fetchTunnel<TunnelPlan>(tunnelPath(target, chosen), controller.signal)
      .then((data) => active && setPlan({ data, loading: false }))
      .catch(
        // The last plan's data is kept, so its checkboxes stay: a refused
        // selection is changed from them, not only by closing (WEB3-6).
        (error: unknown) =>
          active &&
          setPlan((previous) => ({
            data: previous.data,
            error: failure(error),
            loading: false,
          })),
      );
    return () => {
      active = false;
      controller.abort();
    };
  }, [target, chosen, revision]);

  const data = plan.data;
  const offered = data
    ? [...data.mappings.map((m) => m.process), ...data.available].sort()
    : [];
  const selected = new Set(data?.mappings.map((m) => m.process) ?? []);
  // What the shown plan is for: after a refusal, the last selection that
  // planned, which Refresh goes back to rather than resending the refusal.
  function refresh() {
    if (plan.error && data) setChosen([...selected].sort());
    setRevision((r) => r + 1);
  }
  function toggle(process: string) {
    const next = new Set(selected);
    if (next.has(process)) next.delete(process);
    else next.add(process);
    if (next.size) setChosen([...next].sort());
  }
  function runCheck() {
    const controller = new AbortController();
    checking.current?.abort();
    checking.current = controller;
    setCheck({ loading: true, selection });
    fetchTunnel<TunnelCheck>(selection, controller.signal)
      .then((result) => {
        if (controller.signal.aborted) return;
        setCheck({ data: result, loading: false, selection });
        setRevision((r) => r + 1); // the plan's states read the new record
      })
      .catch((error: unknown) => {
        if (controller.signal.aborted) return;
        setCheck({ error: failure(error), loading: false, selection });
      });
  }

  return (
    <section className="panel" aria-label={`Tunnel to ${target}`}>
      <div className="section-heading">
        <h2>Tunnel to {target}</h2>
        <button type="button" data-activity="tunnel.close" onClick={onClose}>
          Close
        </button>
      </div>
      <div className="refresh">
        <span role="status">{plan.loading ? "Loading plan…" : ""}</span>
        <button type="button" data-activity="tunnel.refresh" onClick={refresh}>
          Refresh plan
        </button>
      </div>
      {plan.error && (
        <div className="notice error" role="alert">
          <strong>Could not plan the tunnel</strong>
          <p>{plan.error.message}</p>
          <LocalPortRemedy target={target} message={plan.error.message} />
          {plan.error.status === 401 && (
            <p>Enter the write token in the Services view, then refresh.</p>
          )}
        </div>
      )}
      {data && (
        <>
          <fieldset>
            <legend>Processes to forward</legend>
            {offered.map((process) => (
              <label key={process}>
                <input
                  data-activity="tunnel.process"
                  type="checkbox"
                  checked={selected.has(process)}
                  disabled={
                    plan.loading ||
                    (selected.has(process) && selected.size === 1)
                  }
                  onChange={() => toggle(process)}
                />{" "}
                {process}
              </label>
            ))}
          </fieldset>
          {!plan.error && (
            <>
              <ConnectionRows mappings={data.mappings} />
              <h3>Launch command</h3>
              <pre>
                <code>{data.launch_command}</code>
              </pre>
              <CopyButton
                activity="tunnel.copy-launch"
                label="Copy launch command"
                text={data.launch_command}
              />
              <p className="note">
                The command holds the ssh destination and the ports, never a
                password. Run it on this machine, then check the connections.
              </p>
              <h3>Diagnostics</h3>
              <button
                type="button"
                data-activity="tunnel.check"
                disabled={current.loading}
                onClick={runCheck}
              >
                {current.loading ? "Checking…" : "Check connections"}
              </button>
              {current.error && (
                <div className="notice error" role="alert">
                  <strong>Could not run the check</strong>
                  <p>{current.error.message}</p>
                  <LocalPortRemedy
                    target={target}
                    message={current.error.message}
                  />
                </div>
              )}
              {current.data && (
                <CheckResult target={target} check={current.data} />
              )}
            </>
          )}
        </>
      )}
    </section>
  );
}

/** The Fleet view's copy actions: pick a target, and its tunnel plan's
 *  connection details are listed beside the local fleet (#2035). */
export function FleetConnections() {
  const services = useResource<Services>("/services");
  // The selected workspace's target, until another is picked here (#2029).
  const scoped = useWorkspaceTarget() ?? "";
  const [target, setTarget] = useState(scoped);
  const [followed, setFollowed] = useState(scoped);
  if (followed !== scoped) {
    setFollowed(scoped);
    setTarget(scoped);
  }
  const [plan, setPlan] = useState<{
    data?: TunnelPlan;
    error?: ApiError;
    loading: boolean;
  }>({ loading: false });
  useEffect(() => {
    if (!target) {
      // no target, no rows: never the last target's (#2070)
      setPlan({ loading: false });
      return;
    }
    const controller = new AbortController();
    let active = true;
    setPlan({ loading: true });
    fetchTunnel<TunnelPlan>(tunnelPath(target), controller.signal)
      .then((data) => active && setPlan({ data, loading: false }))
      .catch(
        (error: unknown) =>
          active && setPlan({ error: failure(error), loading: false }),
      );
    return () => {
      active = false;
      controller.abort();
    };
  }, [target]);
  const targets = services.data?.targets ?? [];
  if (!services.data?.writes_enabled || !targets.length) return null;
  return (
    <section className="panel" aria-label="Connection details">
      <h2>Connection details</h2>
      <label>
        Deployment target{" "}
        <select
          data-activity="fleet.tunnel-target"
          value={target}
          onChange={(e) => setTarget(e.target.value)}
        >
          <option value="">Choose a target</option>
          {targets.map((t) => (
            <option key={t.target} value={t.target}>
              {t.target}
            </option>
          ))}
        </select>
      </label>
      {plan.loading && <p role="status">Loading plan…</p>}
      {plan.error && (
        <div className="notice error" role="alert">
          <strong>Could not plan the tunnel</strong>
          <p>{plan.error.message}</p>
          <LocalPortRemedy target={target} message={plan.error.message} />
        </div>
      )}
      {plan.data && <ConnectionRows mappings={plan.data.mappings} />}
    </section>
  );
}
