"""`uqs job preview`: one page of a polling feed, with nothing published (#663).

The preview runs in a short-lived q of its own, as `uqs job runs` reads the run
ledger: the job's closure loaded (as its process loads it, #3324), nothing wired, and the job's
`.qetl.job.stream.preview` called once. In that process the job's publish is
the unwired stub, so a publish reached by any path throws rather than lands -
and the running feed, in its own process, is never touched. The cursor is
read from the same status directory the running feed writes, and only read.
"""

from __future__ import annotations

import re
import subprocess
import tempfile
from datetime import timedelta
from pathlib import Path

from uqs import qjson
from uqs.interpreter import q_interpreter
from uqs.model import load_plan_q
from uqs.model.jobs import job_rows, refuse_a_process
from uqs.paths import UqsError, UqsPaths
from uqs.stack import runs, source_settings
from uqs.stack.env import with_interpreter
from uqs.timerange import TimeRange

#: A job name as q declares it - checked before it is spliced into q.
_JOB = re.compile(r"[A-Za-z][A-Za-z0-9_]*")

#: Marks the result line, so whatever the tree logs while loading is skipped.
_MARK = "UQS_PREVIEW "


#: A line .qetl.log writes outside TorQ: time|level|id|message (log.q's emit).
_LOG_LINE = re.compile(r"^[^|]+\|(TRACE|DEBUG|INFO|WARNING|ERROR)\|([^|]*)\|(.*)$")


def _call(job: str, sample: int, window: TimeRange | None) -> str:
    """The q call the child makes: the next page, the recent span up to the
    child's own now (--last), or a window given outright (--from/--to, --date)."""
    if window is None:
        return f".qetl.job.stream.preview[`{job};{int(sample)}]"
    if window.last is not None:
        ns = window.last // timedelta(microseconds=1) * 1000
        return f".qetl.job.stream.preview_recent[`{job};{int(sample)};`timespan${ns}]"
    start, end = window.bounds
    return (
        f".qetl.job.stream.preview_window[`{job};{int(sample)};"
        f"{runs.to_q_timestamp(start)};{runs.to_q_timestamp(end)}]"
    )


class PreviewFailed(UqsError):
    """A preview that did not produce a result, with what it traced before
    it stopped - so `--trace` still shows the query that failed or hung."""

    def __init__(self, message: str, trace: list[tuple[str, str, str]]):
        super().__init__(message)
        self.trace = trace


def trace_lines(output: str) -> list[tuple[str, str, str]]:
    """(level, id, message) for every .qetl.log line in the child's output."""
    out: list[tuple[str, str, str]] = []
    for line in output.splitlines():
        if m := _LOG_LINE.match(line):
            out.append((m.group(1), m.group(2), m.group(3)))
    return out


def streaming_jobs(paths: UqsPaths) -> set[str]:
    """The streaming jobs - feeds, ETL jobs, normalizers - this tree declares."""
    return {r["job"] for r in job_rows(paths.repo_root) if r["kind"] not in _NOT_STREAMING}


#: The kinds `uqs job list` lists that are no streaming job.
_NOT_STREAMING = ("backfill", "reaction")


def _refuse_unstreamed(paths: UqsPaths, job: str) -> None:
    """A name that is no streaming job, refused by name before q - q's own refusal blamed a
    wiring bug (#1885). A bounded worker or a reaction `uqs job list` lists is named as one."""
    rows = job_rows(paths.repo_root)
    kind = {r["job"]: r["kind"] for r in rows}.get(job)
    if kind is None:
        refuse_a_process(rows, job)
    if kind == "backfill":
        raise UqsError(
            f"{job} is a bounded worker: preview reads a streaming job's next page - "
            f"`uqs job backfill {job} --from A --to B --mode plan` lists a worker's windows"
        )
    if kind == "reaction":
        raise UqsError(
            f"{job} is a reaction: it runs on its worker's published windows and has no "
            "page to preview"
        )
    raise UqsError(f"no streaming job {job!r} - `uqs job list` names them")


def preview(
    paths: UqsPaths,
    job: str,
    sample: int = 5,
    timeout: float = 120,
    trace: bool = False,
    window: TimeRange | None = None,
) -> dict:
    """What `job`'s next page would publish: `.qetl.job.stream.preview`'s result.

    With `trace`, the child runs with TRACE and DEBUG on - every query a fetch
    sends through .qetl.source.ipc_call/ipc/local or .qetl.io.odbc.run_sql,
    before it goes and again when it returns or fails - and the result's
    `trace` holds those lines as (level, id, message). A preview that fails
    or times out raises PreviewFailed carrying them, so the query it stopped
    on is still shown.

    With `window`, the preview is of the rows in that window instead -
    `.qetl.job.stream.preview_recent` for a span up to now (#681),
    `.qetl.job.stream.preview_window` for one given outright (#1735) - fetched
    from a temporary cursor; the saved one is not read.

    @raise UqsError when there is no q, the name is not a job's, or the
    preview itself refuses or fails - with q's own message.
    """
    if not _JOB.fullmatch(job):
        raise UqsError(f"{job!r} is not a streaming job name")
    if job not in streaming_jobs(paths):
        _refuse_unstreamed(paths, job)
    env = with_interpreter(paths)
    q = q_interpreter(env)
    if q is None:
        raise UqsError(
            "no q interpreter - set $QCMD, or put q on PATH; the preview runs the job in q"
        )
    settings, path_vars = source_settings.q_load(paths)
    script = "\n".join(
        [
            # only the job's closure, as its process loads (#3324)
            *load_plan_q.selected_tree([job]),
            *settings,  # the credentials the job's process has (#3346)
            *([".qetl.log.trace 1b;", ".qetl.log.debug 1b;"] if trace else []),
            f"r:@[{{[x] {_call(job, sample, window)}}};::;{{[e] enlist[`error]!enlist e}}];",
            qjson.PRECISION,  # the sample's floats as the job would publish them (#2875)
            f'-1 "{_MARK}",.j.j r;',
            "exit 0",
            "",
        ]
    )
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "preview.q"
        path.write_text(script)
        try:
            result = subprocess.run(
                [str(q), str(path), "-q"],
                cwd=paths.repo_root,
                env={**env, **path_vars, "UQF_STATUS_DIR": str(runs.status_dir(paths))},
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                errors="replace",  # q may print bytes that are not UTF-8
                timeout=timeout,
                check=False,
            )
        except subprocess.TimeoutExpired as exc:
            partial = exc.stdout or ""
            partial = partial.decode(errors="replace") if isinstance(partial, bytes) else partial
            raise PreviewFailed(
                f"preview {job}: no result after {timeout:g}s - a fetch that never returned",
                trace_lines(partial) if trace else [],
            ) from None
    traced = trace_lines(result.stdout) if trace else []
    found = [line[len(_MARK) :] for line in result.stdout.splitlines() if line.startswith(_MARK)]
    if result.returncode != 0 or not found:
        raise PreviewFailed(
            f"the preview did not run:\n{(result.stdout + result.stderr).strip()[-1500:]}", traced
        )
    answer = qjson.loads(found[-1])
    if "error" in answer:
        raise PreviewFailed(f"preview {job}: {answer['error']}", traced)
    if trace:
        answer["trace"] = traced
    return answer
