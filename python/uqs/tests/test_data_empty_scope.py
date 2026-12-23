"""An empty `--table` or `--attachment` is a usage error, never "everything" / "this machine"."""

from __future__ import annotations

import pytest
from typer.testing import CliRunner

import uqs.cli.entry  # noqa: F401 - registers every command on the app
from uqs.cli.common.shared import app
from uqs.cli.data import hdb_scope
from uqs.paths import UqsUsageError


@pytest.mark.parametrize("value", ["", ",", " , "])
def test_a_table_that_names_nothing_is_refused(value):
    with pytest.raises(UqsUsageError, match="names no table"):
        hdb_scope.tables_given([value])
    assert hdb_scope.tables_given(None) == hdb_scope.tables_given([]) == []
    assert hdb_scope.tables_given(["trade,"]) == ["trade"]


@pytest.mark.parametrize(
    "argv",
    [["data", "check"], ["data", "sym", "compact"], ["data", "sym", "check"], ["data", "locks"]],
)
def test_an_empty_attachment_is_refused_not_read_as_this_runtime(argv):
    result = CliRunner().invoke(app, [*argv, "--attachment", ""])
    assert result.exit_code == 2, result.output
    assert "'' is not an attachment name" in result.output


def test_an_empty_template_is_refused_not_read_as_the_latest(log_text):
    result = CliRunner().invoke(app, ["data", "check", "--template", ""])
    assert result.exit_code == 2, result.output


def test_an_empty_table_is_a_refusal_not_a_traceback(log_text):
    result = CliRunner().invoke(app, ["data", "check", "--table", ""])
    assert result.exit_code == 2, result.output
    assert "names no table" in log_text()
