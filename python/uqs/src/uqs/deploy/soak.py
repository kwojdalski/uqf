"""The soak stage: let data flow, then judge each started streaming job by its own
stream_health record (#832). Split from stages.py, which holds the stages that
change the server."""

from __future__ import annotations

import json
import time

from uqs.deploy.config import UNPARSED, DeployError
from uqs.deploy.remote import q
from uqs.deploy.server import Server

#: Run from the release with its deploy.env, after a soak that began at
#: argv[1] (epoch seconds, the server's clock): a verdict for each streaming
#: process among argv[2] (comma-separated), from the release's own
#: stream_health reader and pipeline registry. .z.p, which each record's `at`
#: is, is UTC; .j.j writes it `2026-11-09T11:35:54.823627317` on KDB-X and
#: with a `D` for the `T` on PeachQ, and fromisoformat takes either (#2392).
#: `failing` is only "a batch failed since the previous beat", so a job is
#: also failing when its `last_failure_at` (`string .z.p`, dotted:
#: `2026.11.09D14:57:46.381332562`) falls inside the soak (#2474). A record whose
#: writer no longer runs is no beat: the job died after its last one (#3322).
SOAK_PY = r"""
import json, sys
from datetime import UTC, datetime
from uqs.model.pipeline import PipelineKind
from uqs.model.registry import PIPELINES
from uqs.paths import default_paths
from uqs.stack import stream_health
since = float(sys.argv[1])
started = {p for p in sys.argv[2].split(",") if p}
streaming = {p.procname for p in PIPELINES if p.kind is not PipelineKind.BACKFILL}
records = stream_health.read(default_paths())
out = {}
def epoch(text):
    day, clock = text[:10].replace(".", "-"), text[11:]
    stamp, _, fraction = clock.partition(".")
    at = datetime.fromisoformat(f"{day}T{stamp}.{(fraction or '0')[:6].ljust(6, '0')}")
    return at.replace(tzinfo=UTC).timestamp()
def verdict(r):
    if r is None:
        return "no beat", "it wrote no stream_health record"
    if not stream_health.running(r):
        return "no beat", f"the process that wrote its record (pid {r.get('pid')}) is not running"
    if epoch(str(r.get("at", ""))) < since:
        return "no beat", f"its last record is from {r['at']}, before the soak"
    failed_at = str(r.get("last_failure_at") or "")
    if r.get("failing") or (failed_at and epoch(failed_at) >= since):
        return "failing", f"{r.get('failed')} batch(es) failed, last: {r.get('last_error')}"
    return "ok", f"{r.get('ok')} batch(es), none failed during the soak"
for proc in sorted(started & streaming):
    v, detail = verdict(records.get(proc))
    out[proc] = {"verdict": v, "detail": detail}
print(json.dumps(out))
"""


class Soaking(Server):
    """The soak, on top of what Server reads and locks."""

    def soak(self, release: str, processes: list[str]) -> dict:
        """Let data flow for --soak seconds, then judge every started
        streaming job by its own stream_health record (#832), read by the
        release's own code (SOAK_PY). A job that is failing, or wrote no record
        since the soak began - on the server's clock - fails it."""
        seconds = self.cfg.soak or 0
        since = self.run("soak", "reading the server's clock", "date +%s").strip()
        time.sleep(seconds)
        out = self.run(
            "soak",
            "reading the streaming jobs' health",
            *self.in_release(
                release,
                f".venv/bin/python -c {q(SOAK_PY)} {q(since.splitlines()[-1])} "
                f"{q(','.join(processes))}",
            ),
        )
        try:
            jobs = json.loads(out.strip().splitlines()[-1])
        except UNPARSED:
            raise DeployError("soak", "the soak check printed no result") from None
        bad = {p: j for p, j in jobs.items() if j["verdict"] != "ok"}
        result = {"seconds": seconds, "passed": not bad, "jobs": jobs}
        if bad:
            why = "; ".join(f"{p}: {j['verdict']} - {j['detail']}" for p, j in sorted(bad.items()))
            result["reason"] = why
        return result
