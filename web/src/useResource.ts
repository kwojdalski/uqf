import { useEffect, useRef, useState } from "react";
import { ApiError, request } from "./api/client";
import { noteResource } from "./activity";
import { isNeutral, useWorkspace } from "./workspace";

export function useResource<T>(
  path: string | null,
  body?: string,
  poll = true,
  // `Bearer <token>` for a read that reaches a server over ssh - /compare
  // naming a target (#2066). Not part of the key: the same read either way.
  authorization?: string,
) {
  const [revision, setRevision] = useState(0);
  const [paused, updatePaused] = useState(false);
  const pausedRef = useRef(false);
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const lastCadence = useRef({ key: "", seconds: 5, polls: false });
  // The workspace is part of what is asked (#2029): a switch is a new key,
  // so what was shown for the old one is dropped, not kept as "last result".
  // Not for a neutral route, which reads no stack: its answer stands, and a
  // switch neither aborts nor re-asks it - /compare is not run again (#3186).
  const current = useWorkspace();
  const neutral = path !== null && isNeutral(path);
  const workspace = neutral ? undefined : current;
  const key = `${workspace ?? ""}\n${path}\n${body ?? ""}`;
  const [state, setState] = useState<{
    key?: string;
    data?: T;
    error?: ApiError;
    loading: boolean;
    /** The workspace `data` and `error` came from. */
    target?: string;
    updated?: Date;
    cadence?: number;
    /** Whether the failure in `error` is asked again without the operator. */
    retrying?: boolean;
  }>({ loading: false });
  useEffect(() => {
    if (!path) {
      setState({ loading: false });
      return;
    }
    let active = true;
    const controller = new AbortController();
    if (lastCadence.current.key !== key)
      lastCadence.current = { key, seconds: 5, polls: false };
    let cadence = lastCadence.current.seconds;
    let retries = 0;
    let foreign = 0;
    setState((previous) =>
      previous.key === key
        ? { ...previous, loading: true }
        : { key, loading: true },
    );
    async function load() {
      setState((previous) => ({ ...previous, loading: true }));
      try {
        const data = await request<T>(
          path!,
          controller.signal,
          body,
          undefined,
          authorization,
        );
        if (!active) return;
        const seconds = (data as { poll_seconds?: number }).poll_seconds;
        const canPoll =
          typeof seconds === "number" &&
          Number.isFinite(seconds) &&
          seconds > 0;
        if (canPoll) {
          cadence = seconds;
          lastCadence.current = { key, seconds, polls: true };
        }
        setState({
          key,
          data,
          target: workspace,
          loading: false,
          updated: new Date(),
          cadence: canPoll ? cadence : undefined,
        });
        retries = 0;
        foreign = 0;
        if (poll && canPoll && !pausedRef.current)
          timer.current = setTimeout(() => {
            noteResource("poll", path!);
            void load();
          }, cadence * 1000);
      } catch (error) {
        if (!active) return;
        const failure =
          error instanceof ApiError ? error : new ApiError(String(error));
        // A body is a query the operator submitted: until it is answered it is
        // sent once, unless our API says that it did not run. The server may
        // still be at one a proxy gave up on. One that polls since goes on.
        const submitted = body !== undefined && !lastCadence.current.polls;
        const again =
          poll && failure.transient && !(failure.unmarked && submitted);
        setState((previous) => ({
          ...previous,
          error: failure,
          target: workspace,
          loading: false,
          retrying: again,
        }));
        if (again && !pausedRef.current) {
          // An answer that is not our API's: each such retry waits twice as
          // long as the last, up to a minute.
          foreign =
            failure.unmarked && (failure.status > 0 || body !== undefined)
              ? foreign + 1
              : 0;
          const wait =
            foreign > 1
              ? Math.max(cadence, Math.min(cadence * 2 ** (foreign - 1), 60))
              : cadence;
          timer.current = setTimeout(() => {
            noteResource("retry", path!, ++retries);
            void load();
          }, wait * 1000);
        }
      }
    }
    void load();
    return () => {
      active = false;
      clearTimeout(timer.current);
      controller.abort();
    };
  }, [path, body, key, poll, revision, workspace, authorization]);
  function setPaused(value: boolean) {
    pausedRef.current = value;
    updatePaused(value);
    clearTimeout(timer.current);
    if (!value) setRevision((value) => value + 1);
  }
  return {
    ...state,
    paused,
    setPaused,
    refresh: () => setRevision((value) => value + 1),
  };
}
