import { useEffect, useRef, useState } from "react";
import { ConfigHistory } from "./ConfigHistory";
import { FileDelete } from "./FileDelete";
import { FileTable } from "./FileTable";
import { ApiError, request, writeToken } from "./api/client";
import type { HistoryOps, PushOps } from "./api/config_push";
import {
  type RemoteEntry,
  type RemoteFiles,
  remoteFilesPath,
} from "./api/services";
import { UploadPanel, type Uploader } from "./UploadPanel";

/** The fields of the release's deploy report worth a glance, in order. */
const REPORT_FIELDS = [
  "revision",
  "status",
  "stage",
  "profile",
  "previous_release",
  "error",
];

/** One directory under a registered target's deployment root (#1950).
 *
 *  Each listing is an ssh round trip the API makes with the release's own
 *  Python, so nothing here polls: a listing is fetched when the target or
 *  directory changes, and again only on Refresh. It reads; nothing on this
 *  page deploys, starts or stops anything. Links and special files are shown
 *  blocked and cannot be opened - the API refuses them too. The parent
 *  renders it with `key={target}`, so another target starts at its root. */
export function FileBrowser({
  target,
  onClose,
  uploader,
  pushes,
  history,
}: {
  target: string;
  onClose: () => void;
  /** Injectable for tests; the real one PUTs over XMLHttpRequest. */
  uploader?: Uploader;
  /** Injectable for tests: opening and closing a push (#2002). */
  pushes?: PushOps;
  /** Injectable for tests: the push history's reads and restore. */
  history?: HistoryOps;
}) {
  const [selected, setSelected] = useState<string[]>([]);
  const [deleting, setDeleting] = useState(false);
  const [path, setPath] = useState("");
  const [revision, setRevision] = useState(0);
  const [state, setState] = useState<{
    data?: RemoteFiles;
    error?: ApiError;
    loading: boolean;
  }>({ loading: true });
  // The newest listing asked for: only its answer is shown, so an older one
  // that lands late cannot bring back an entry deleted since.
  const newest = useRef(0);

  useEffect(() => {
    const controller = new AbortController();
    const ask = ++newest.current;
    setState((previous) => ({ ...previous, loading: true }));
    const token = writeToken.get();
    request<RemoteFiles>(
      remoteFilesPath(target, path),
      controller.signal,
      undefined,
      "GET",
      token ? `Bearer ${token}` : undefined,
    )
      .then((data) => {
        if (ask === newest.current) setState({ data, loading: false });
      })
      .catch((error: unknown) => {
        if (ask !== newest.current) return;
        const failure =
          error instanceof ApiError ? error : new ApiError(String(error));
        // Keep the listing that was shown only if it is still this directory.
        setState((previous) => ({
          data:
            previous.data?.target === target && previous.data.path === path
              ? previous.data
              : undefined,
          error: failure,
          loading: false,
        }));
      });
    return () => {
      controller.abort();
    };
  }, [target, path, revision]);

  const data = state.data;
  // The last directory listed. The upload panel is kept on it while a
  // listing fails rather than unmounted, which would abort an upload in
  // flight and drop its queue (WEB-8): its destination is pinned where the
  // files were queued, not to the directory now open.
  const listed = useRef<{ dest: string; path: string } | null>(null);
  if (data) listed.current = { dest: data.dest, path: data.path };
  const crumbs = path ? path.split("/") : [];
  const release = data?.release;
  return (
    <section className="panel" aria-label={`Files on ${target}`}>
      <div className="section-heading">
        <h2>Files on {target}</h2>
        <button
          type="button"
          data-activity="files.close"
          disabled={deleting}
          onClick={onClose}
        >
          Close
        </button>
      </div>
      {data && (
        <p className="note">
          Deployment root: <code>{data.dest}</code>
        </p>
      )}
      <nav aria-label="Path" className="crumbs">
        <button
          type="button"
          data-activity="files.root"
          disabled={deleting}
          onClick={() => setPath("")}
        >
          root
        </button>
        {crumbs.map((crumb, index) => (
          <span key={index}>
            {" / "}
            <button
              type="button"
              data-activity="files.crumb"
              disabled={deleting}
              onClick={() => setPath(crumbs.slice(0, index + 1).join("/"))}
            >
              {crumb}
            </button>
          </span>
        ))}
      </nav>
      <div className="refresh">
        <span role="status">{state.loading ? "Loading…" : ""}</span>
        <button
          type="button"
          data-activity="files.up"
          disabled={deleting || !path}
          onClick={() => setPath(crumbs.slice(0, -1).join("/"))}
        >
          Up
        </button>
        <button
          type="button"
          data-activity="files.refresh"
          disabled={deleting}
          onClick={() => setRevision((r) => r + 1)}
        >
          Refresh
        </button>
      </div>
      {state.error && (
        <div className="notice error" role="alert">
          <strong>Could not list this directory</strong>
          <p>{state.error.message}</p>
          {state.error.status === 401 && (
            <p>Enter the write token in the Services view, then refresh.</p>
          )}
        </div>
      )}
      {release && (
        <dl className="summary" aria-label="Release">
          <div>
            <dt>release</dt>
            <dd>{release.release ?? release.current ?? "none"}</dd>
          </div>
          {REPORT_FIELDS.filter(
            (key) =>
              release.report?.[key] !== undefined &&
              release.report?.[key] !== null &&
              release.report?.[key] !== "",
          ).map((key) => (
            <div key={key}>
              <dt>{key.replaceAll("_", " ")}</dt>
              <dd>{String(release.report?.[key])}</dd>
            </div>
          ))}
        </dl>
      )}
      {release?.report_error && (
        <p className="note">Deployment report: {release.report_error}</p>
      )}
      {data && (
        <FileDelete
          key={`delete:${target}:${path}`}
          target={target}
          dest={data.dest}
          // Only what the listing still shows: a selection whose entries
          // are gone - the directory emptied, so the table that would report
          // the change is not rendered - must not stay armed (#3186).
          paths={selected
            .filter((name) => data.entries.some((e) => e.name === name))
            .map((name) => (data.path ? `${data.path}/${name}` : name))}
          disabled={state.loading || data.path !== path || Boolean(state.error)}
          onBusy={setDeleting}
          onRefresh={async () => {
            const token = writeToken.get();
            const ask = ++newest.current;
            try {
              const fresh = await request<RemoteFiles>(
                remoteFilesPath(target, path),
                new AbortController().signal,
                undefined,
                "GET",
                token ? `Bearer ${token}` : undefined,
              );
              if (ask === newest.current)
                setState({ data: fresh, loading: false });
            } catch (error) {
              // a newer listing answers for itself
              if (ask !== newest.current) return;
              const failure =
                error instanceof ApiError ? error : new ApiError(String(error));
              setState((previous) => ({
                ...previous,
                error: failure,
                loading: false,
              }));
              throw failure;
            }
          }}
        />
      )}
      {data &&
        (data.entries.length === 0 ? (
          <p className="empty">This directory is empty.</p>
        ) : (
          <FileTable
            onSelectionChange={setSelected}
            key={`${target}:${path}`}
            entries={data.entries}
            disabled={
              deleting ||
              state.loading ||
              data.path !== path ||
              Boolean(state.error)
            }
            onOpen={(name) =>
              setPath(data.path ? `${data.path}/${name}` : name)
            }
          />
        ))}
      {data?.truncated && (
        <p className="note">
          Showing the first {data.entries.length} of{" "}
          {data.total ?? "too many to count"} entries.
        </p>
      )}
      <p className="note">
        Browsing uses ssh with the release&apos;s own Python. Deletion requires
        confirmation. Links and special files are not followed.
      </p>
      {listed.current && (
        <UploadPanel
          target={target}
          dest={listed.current.dest}
          directory={listed.current.path}
          onUploaded={() => setRevision((r) => r + 1)}
          uploader={uploader}
          pushes={pushes}
        />
      )}
      {/* Kept like the upload panel: a restore's outcome must be shown even
          if the directory opened meanwhile fails to list. */}
      {listed.current && (
        <ConfigHistory
          target={target}
          ops={history}
          onRestored={() => setRevision((r) => r + 1)}
        />
      )}
    </section>
  );
}
