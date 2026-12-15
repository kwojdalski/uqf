"""UQS2-3: `uqs job remove` takes a table's `.condition` and `.equivalence` lines with it."""

from __future__ import annotations

from uqs.scaffold.remove_edits import drop_definition

TEXT = """.qetl.plant.keep:([]time:`timestamp$())

.qetl.plant.gone:([]time:`timestamp$())
.qetl.plant.condition[`gone;`ok;"not null time"];
.qetl.plant.equivalence[`gone;`events];
.qetl.plant.condition[`keep;`ok;"not null time"];
"""


def test_condition_and_equivalence_go_with_their_table():
    out = drop_definition(TEXT, "gone")
    assert "`gone;" not in out and ".qetl.plant.gone" not in out
    assert ".qetl.plant.condition[`keep;" in out
