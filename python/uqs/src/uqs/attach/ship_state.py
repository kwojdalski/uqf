"""The throwaway state directory of a shipped backfill's extractor (#3548).

The extractor files coverage as it keeps each window's message in the spool - it cannot tell a
kept message from a written one - so its state directory is a copy, seeded with the destination's
coverage (the windows it plans from) and thrown away with the run. The real ledger moves only for
the batches an import reports committed (scripts/jobs/attached_ship_cover.q).
"""

from __future__ import annotations

import shutil
from pathlib import Path

from uqs.attach.backfill import Destination

#: The coverage ledger's file in a state directory (.qetl.coverage.ledger_path).
LEDGER = "etl_coverage"


def scratch(dest: Destination, spool: Path) -> Path:
    """The extractor's state directory beside `spool`: named as the destination's, which the
    runner checks, and holding its coverage as it stands."""
    mine = spool.parent / "state" / dest.state_dir.name
    mine.mkdir(parents=True, exist_ok=True)
    if (dest.state_dir / LEDGER).is_file():
        shutil.copy2(dest.state_dir / LEDGER, mine / LEDGER)
    return mine
