"""Tests for the `diagrams` target of `scripts/generate/derive.py`, whose renderer
is `scripts/generate/diagrams.py` - and mostly for the two ways it can
pass while checking nothing.

The gate's whole job is to fail when a committed `.svg` no longer matches
its `.d2`, and it has two deliberate escape hatches: no `d2` on PATH, and a
`d2` whose version is not the one the SVGs were rendered with. Both are
right - the bytes are only comparable for one renderer - and both turn the
gate off. An escape hatch nobody checks is how a gate ends up green over
code it has stopped reading, which is the failure this repository keeps
finding (`docs/man.q` called itself generated while covering 78 of 348
functions).

So the cases below are: it FIRES on a stale render, it PASSES on a matching
one, each skip path is taken only for its own reason and says so, and an
empty source directory is an error rather than a quiet success.
"""

from __future__ import annotations

import importlib.util
import re
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]

# scripts/ is not a package, so the script is loaded by path - the same
# idiom test_check_doc_references.py uses, and for the same reason. The
# renderer is loaded through derive.load, so a test patches the very module
# the target uses.
_SPEC = importlib.util.spec_from_file_location(
    "derive", REPO / "scripts" / "generate" / "derive.py"
)
assert _SPEC and _SPEC.loader
derive = importlib.util.module_from_spec(_SPEC)
sys.modules["derive"] = derive
_SPEC.loader.exec_module(derive)
diagrams = derive.load("diagrams")


def _renderable() -> bool:
    """Whether the d2 on this machine is the one the SVGs were rendered with."""
    return diagrams.installed_version() == diagrams.D2_VERSION


requires_d2 = pytest.mark.skipif(
    not _renderable(),
    reason=f"needs d2 {diagrams.D2_VERSION} on PATH",
)


@pytest.fixture
def diagram_dir(tmp_path, monkeypatch):
    """A throwaway diagrams directory, so a test never rewrites the real SVG."""
    monkeypatch.setattr(diagrams, "DIAGRAMS", tmp_path)
    monkeypatch.setattr(diagrams, "REPO", tmp_path)
    return tmp_path


def _check() -> int:
    """Run the gate in check mode.

    One helper for every mode, so a test cannot hand the target a different
    mode by accident - which would read as the gate being wrong rather than
    the test.
    """
    return _run("--check")


def _run(*args: str) -> int:
    return derive.main(["diagrams", *args])


def _write_source(directory: Path, label: str = "one") -> Path:
    source = directory / "sample.d2"
    source.write_text(f'a: "{label}"\nb: "two"\na -> b\n')
    return source


# --------------------------------------------------------------- it fires


@requires_d2
def test_a_stale_svg_is_reported(diagram_dir, capsys):
    source = _write_source(diagram_dir)
    diagrams.render(source, source.with_suffix(".svg"))
    # The edit a contributor forgets to re-render.
    _write_source(diagram_dir, label="one, renamed")
    svg = source.with_suffix(".svg")
    committed = svg.read_bytes()

    assert _check() == 1
    assert "sample.d2 has changed since it was rendered" in capsys.readouterr().err
    assert svg.read_bytes() == committed, "--check rewrote the stale SVG"


@requires_d2
def test_a_missing_svg_is_reported(diagram_dir, capsys):
    _write_source(diagram_dir)
    assert _check() == 1
    assert "is missing" in capsys.readouterr().err
    assert not (diagram_dir / "sample.svg").exists(), "--check rendered into the tree"


@requires_d2
def test_a_matching_svg_passes(diagram_dir):
    source = _write_source(diagram_dir)
    diagrams.render(source, source.with_suffix(".svg"))
    assert _check() == 0


@requires_d2
def test_rendering_then_checking_is_clean(diagram_dir):
    """Render mode must produce something check mode accepts, or the fix the
    failure message tells you to run does not fix it."""
    _write_source(diagram_dir)
    assert _run() == 0
    assert _check() == 0


# ------------------------------------------------- and the ways it goes quiet


def test_an_absent_d2_skips_and_says_so(diagram_dir, monkeypatch, capsys):
    _write_source(diagram_dir)
    monkeypatch.setattr(diagrams, "installed_version", lambda: None)
    assert _check() == 0
    assert "no d2 on PATH" in capsys.readouterr().out


def test_a_different_d2_version_skips_and_names_both(diagram_dir, monkeypatch, capsys):
    """Not a failure: a different renderer emits different, equally correct
    bytes, and reporting that as a stale diagram would start a re-render war
    between two contributors.
    """
    _write_source(diagram_dir)
    monkeypatch.setattr(diagrams, "installed_version", lambda: "v9.9.9")
    assert _check() == 0
    out = capsys.readouterr().out
    assert "v9.9.9" in out and diagrams.D2_VERSION in out


def test_require_fails_when_d2_is_absent(diagram_dir, monkeypatch, capsys):
    """CI passes --require: a skip there is the gate green over nothing."""
    _write_source(diagram_dir)
    monkeypatch.setattr(diagrams, "installed_version", lambda: None)
    assert _run("--check", "--require") == 1
    assert "--require needs d2" in capsys.readouterr().err


def test_require_fails_on_a_different_d2_version(diagram_dir, monkeypatch, capsys):
    _write_source(diagram_dir)
    monkeypatch.setattr(diagrams, "installed_version", lambda: "v9.9.9")
    assert _run("--check", "--require") == 1
    err = capsys.readouterr().err
    assert "v9.9.9" in err and diagrams.D2_VERSION in err


def test_print_version_is_the_pin(capsys):
    assert _run("--print-version") == 0
    assert capsys.readouterr().out.strip() == diagrams.D2_VERSION


def test_an_empty_diagram_directory_is_an_error(diagram_dir, capsys):
    """A moved directory must fail loudly rather than gate nothing - the same
    refusal the etl-layering check makes over an empty namespace set."""
    assert _check() == 1
    assert "no .d2 sources" in capsys.readouterr().err


# --------------------------------------------------- the committed diagram


@requires_d2
def test_the_repositorys_own_svg_is_current():
    """The gate, run for real. This is the assertion CI makes."""
    assert _check() == 0


# --------------------------------------------- hover text and links (#3114)

# A shape with a tooltip and a link, as d2 v0.10 writes it: the <title> inside
# the shape, a link around it, and an icon group (with nested groups of its own)
# beside it.
_SHAPE = (
    '<a href="../x.html" xlink:href="../x.html"><g class="eA== b"><g class="shape"><rect/></g>'
    "<text>x</text><title>what x is</title></g></a>"
)
_ICON = (
    '<g transform="translate(1 2)" class="appendix-icon"><title>what x is</title>'
    '<svg><g clip-path="url(#c)"><path/></g>'
    '<defs><clipPath id="c"><rect/></clipPath></defs></svg></g>'
)


def test_interactive_removes_the_icons_and_keeps_the_hover_text():
    out = diagrams.interactive("<svg>" + _SHAPE + _ICON + _ICON + "<g>after</g></svg>")
    assert "appendix-icon" not in out
    assert out.count("<title>what x is</title>") == 1, "the shape's own title stays"
    assert out.endswith("<g>after</g></svg>"), "nothing after an icon is eaten"


def test_interactive_opens_links_in_the_whole_page():
    """The site embeds the SVG with <object>: without _top a link would load
    inside the diagram's frame."""
    assert '<a target="_top" href="../x.html"' in diagrams.interactive(_SHAPE)


def test_interactive_leaves_a_diagram_with_neither_unchanged():
    plain = "<svg><g><rect/></g></svg>"
    assert diagrams.interactive(plain) == plain


#: Pages the site writes before it renders, and git never holds: the q API
#: reference (_quarto.yml's pre-render, scripts/generate/q_api_docs.py).
GENERATED_PAGES = ("reference/q-api/",)


def test_every_relative_diagram_link_is_a_real_page():
    """A relative link in a diagram is a docs page on the site, resolved from
    docs/diagrams/: docs/<page>.md must exist, or the node links to a 404. No
    link checker reads the .d2 sources, so this does."""
    links = {
        (source.name, link)
        for source in sorted((REPO / "docs" / "diagrams").glob("*.d2"))
        for link in re.findall(r'link: "(\.\./[^"#]+)(?:#[^"]*)?"', source.read_text())
    }
    assert links, "the diagrams link their nodes to their pages"
    for name, link in sorted(links):
        path = link.removeprefix("../").removesuffix(".html")
        if path.startswith(GENERATED_PAGES):
            continue
        page = REPO / "docs" / (path + ".md")
        assert page.is_file(), f"{name}: {link} has no {page.relative_to(REPO)}"


def test_the_site_embeds_every_diagram_interactively():
    """GitHub shows a diagram as an image; the site swaps it for an <object>
    so its hover text and links work, and must carry the files."""
    config = (REPO / "docs" / "_quarto.yml").read_text()
    assert "interactive-diagrams.lua" in config
    assert "- diagrams/*.svg" in config
    lua = (REPO / "docs" / "interactive-diagrams.lua").read_text()
    assert "<object data=" in lua and "revealjs" in lua
