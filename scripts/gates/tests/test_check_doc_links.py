"""Tests for `scripts/gates/check_doc_links.py`'s anchor pass (#1336).

Quarto resolves a link's target file but not its `#fragment`, so the gate
checks fragments itself. It skipped same-page `](#anchor)` links on the belief
that Quarto caught those; it does not, so renaming a heading broke every
in-page link to it with the gate green. The anchor pass needs no Quarto, so
these run everywhere.
"""

from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

_SPEC = importlib.util.spec_from_file_location(
    "check_doc_links",
    Path(__file__).resolve().parents[3] / "scripts" / "gates" / "check_doc_links.py",
)
assert _SPEC and _SPEC.loader
links = importlib.util.module_from_spec(_SPEC)
sys.modules["check_doc_links"] = links
_SPEC.loader.exec_module(links)


def _docs(root: Path, files: dict[str, str]) -> Path:
    for rel, text in files.items():
        (root / rel).write_text(text)
    return root


def test_a_broken_same_page_anchor_is_reported(tmp_path):
    docs = _docs(tmp_path, {"page.md": "## Real section\n\nSee [setup](#no-such-section).\n"})
    assert links.broken_anchors(docs) == [("page.md", "#no-such-section")]


def test_a_same_page_anchor_to_a_real_heading_passes(tmp_path):
    docs = _docs(tmp_path, {"page.md": "## Real section\n\nSee [it](#real-section).\n"})
    assert links.broken_anchors(docs) == []


def test_a_broken_anchor_in_another_page_is_still_reported(tmp_path):
    docs = _docs(
        tmp_path,
        {
            "page.md": "See [other](other.md#no-such-section) and [ok](other.md#there).\n",
            "other.md": "## There\n",
        },
    )
    assert links.broken_anchors(docs) == [("page.md", "other.md#no-such-section")]


def test_a_link_with_a_title_and_a_reference_link_are_checked_too(tmp_path):
    """D12: only an inline link closed right after the fragment was read."""
    docs = _docs(
        tmp_path,
        {
            "page.md": (
                'A [d](other.md#nope "title") and [e][r] and [ok](other.md#there "t").\n\n'
                '[r]: other.md#nope2\n[s]: other.md#there "title"\n'
            ),
            "other.md": "## There\n",
        },
    )
    assert links.broken_anchors(docs) == [
        ("page.md", "other.md#nope"),
        ("page.md", "other.md#nope2"),
    ]


def test_an_absolute_url_is_not_ours_to_check(tmp_path):
    docs = _docs(tmp_path, {"page.md": "[x](https://example.com/a#nowhere)\n"})
    assert links.broken_anchors(docs) == []


def test_a_quarto_document_is_read_and_linked_to(tmp_path):
    """A .qmd's links were never checked, nor a link into one (#3187, GATES-7)."""
    docs = _docs(
        tmp_path,
        {
            "deck.qmd": "---\ntitle: x\n---\n## Only heading\n\n[a](page.md#gone) [b](#nope)\n",
            "page.md": "## Here\n\n[c](deck.qmd#only-heading) [d](deck.qmd#missing)\n",
        },
    )
    assert links.broken_anchors(docs) == [
        ("deck.qmd", "page.md#gone"),
        ("deck.qmd", "#nope"),
        ("page.md", "deck.qmd#missing"),
    ]


def test_an_explicit_id_replaces_the_text_slug(tmp_path):
    """`## Run {#sec-run}` is `#sec-run` under Quarto; `#run` resolves in neither
    Quarto nor GitHub (#3187, GATES-9)."""
    docs = _docs(
        tmp_path, {"page.md": "## Run the stack {#sec-run}\n\n[a](#sec-run) [b](#run-the-stack)\n"}
    )
    assert links.broken_anchors(docs) == [("page.md", "#run-the-stack")]


def test_a_heading_inside_an_html_comment_gives_no_anchor(tmp_path):
    """#3542 SC-2."""
    page = "<!--\n## Hidden\n-->\n## Shown\n\n[a](#hidden) [b](#shown)\n"
    assert links.broken_anchors(_docs(tmp_path, {"page.md": page})) == [("page.md", "#hidden")]


def test_a_multi_line_setext_heading_is_slugged_from_all_its_lines(tmp_path):
    """#3542 SC-7: the slug was made from the last line alone."""
    page = "Part one\nand part two\n======\n\n[a](#part-one-and-part-two) [b](#and-part-two)\n"
    assert links.broken_anchors(_docs(tmp_path, {"page.md": page})) == [
        ("page.md", "#and-part-two")
    ]


def test_a_directory_link_and_an_angle_bracket_link_are_checked(tmp_path):
    """#3542 SC-8: `[x](dir/#a)` and `[x](<f.md#a>)` were never anchor-checked."""
    (tmp_path / "dir").mkdir()
    (tmp_path / "dir" / "index.md").write_text("## Real\n")
    page = "[a](dir/#real) [b](dir/#nope) [c](<f.md#real>) [d](<f.md#nope>)\n"
    docs = _docs(tmp_path, {"page.md": page, "f.md": "## Real\n"})
    assert links.broken_anchors(docs) == [("page.md", "dir/#nope"), ("page.md", "f.md#nope")]


def test_a_setext_heading_is_a_heading(tmp_path):
    """The comment claimed setext headings; only ATX ones were read (#3187, GATES-10)."""
    text = (
        "---\ntitle: front matter\n---\n"
        "Setext Title\n============\n\nSecond one\n----------\n\n"
        "- a list item\n---\n\n"
        "[a](#setext-title) [b](#second-one) [c](#a-list-item) [d](#title-front-matter)\n"
    )
    docs = _docs(tmp_path, {"page.md": text})
    assert links.broken_anchors(docs) == [
        ("page.md", "#a-list-item"),
        ("page.md", "#title-front-matter"),
    ]


@pytest.mark.parametrize(
    ("heading", "anchor"),
    [
        # Each space is a hyphen: punctuation between two spaces leaves two (#2407).
        ("2 · The tickerplant", "2--the-tickerplant"),
        ("A & B", "a--b"),
        # `_` inside inline code is kept, as GitHub keeps it.
        ("The `snake_case_name` field", "the-snake_case_name-field"),
        (
            "`crypto_trades.source_time`: history has no venue time (#1936)",
            "crypto_tradessource_time-history-has-no-venue-time-1936",
        ),
        ("Plain snake_case words", "plain-snake_case-words"),
        ("An *emphasised* and _underlined_ word", "an-emphasised-and-underlined-word"),
    ],
)
def test_the_slug_is_githubs(heading, anchor):
    assert links.slug(heading) == anchor


def test_a_repeated_heading_is_numbered_as_github_numbers_it(tmp_path):
    page = tmp_path / "page.md"
    page.write_text("## Overview\n\n## Overview\n\n## Overview\n")
    assert {"overview", "overview-1", "overview-2"} <= links.anchors_in(page)


def test_a_link_github_would_not_resolve_is_reported(tmp_path):
    docs = _docs(
        tmp_path,
        {
            "page.md": "[bad](t.md#2-the-tickerplant) [ok](t.md#2--the-tickerplant)\n",
            "t.md": "## 2 · The tickerplant\n",
        },
    )
    assert links.broken_anchors(docs) == [("page.md", "t.md#2-the-tickerplant")]


def test_a_heading_inside_a_tilde_fence_gives_no_anchor(tmp_path):
    """`~~~` fences were unknown, so a `# comment` in one was a heading (GATES-17)."""
    page = "## Real\n\n~~~q\n# not a heading\n~~~\n\nSee [x](#not-a-heading).\n"
    assert links.broken_anchors(_docs(tmp_path, {"page.md": page})) == [
        ("page.md", "#not-a-heading")
    ]


def test_a_link_inside_a_fence_is_code_not_a_link(tmp_path):
    page = "## Real\n\n```md\nSee [x](#gone).\n```\n\n~~~~\n```\n[y](#also-gone)\n~~~~\n"
    assert links.broken_anchors(_docs(tmp_path, {"page.md": page})) == []


def test_the_real_docs_resolve():
    assert links.broken_anchors() == []


@pytest.fixture
def rendered_site(monkeypatch):
    """A renderer that writes a site, just as Quarto does even on warnings."""
    outputs = []

    def render(exe, out_dir):
        path = Path(out_dir)
        path.mkdir(parents=True, exist_ok=True)
        (path / "index.html").write_text("<h1>Checked site</h1>")
        outputs.append(path)
        return 0, ["[ 1/1] page.md"]

    monkeypatch.setattr(links, "quarto", lambda: "quarto")
    monkeypatch.setattr(links, "render", render)
    monkeypatch.setattr(links, "broken_anchors", lambda: [])
    return outputs


def test_an_explicit_output_keeps_the_checked_site(tmp_path, rendered_site):
    out = tmp_path / "site"
    assert links.main(["--output-dir", str(out)]) == 0
    assert (out / "index.html").read_text() == "<h1>Checked site</h1>"
    assert rendered_site == [out]


def test_a_default_render_still_leaves_no_artifacts(rendered_site):
    assert links.main([]) == 0
    assert len(rendered_site) == 1
    assert not rendered_site[0].exists()


@pytest.mark.parametrize(
    ("code", "lines", "anchors", "message"),
    [
        (0, ["[ 1/1] page.md", "Unable to resolve link target: gone.md"], [], "gone.md"),
        (0, ["Unable to resolve crossref: sec-gone"], [], "sec-gone"),
        (0, [], [("page.md", "#gone")], "#gone"),
        (1, ["ERROR: render failed"], [], "render failed"),
    ],
)
def test_keeping_the_output_still_fails_broken_links_and_renders(
    tmp_path, monkeypatch, rendered_site, capsys, code, lines, anchors, message
):
    monkeypatch.setattr(links, "render", lambda *_: (code, lines))
    monkeypatch.setattr(links, "broken_anchors", lambda: anchors)
    assert links.main(["--output-dir", str(tmp_path / "site")]) == 1
    assert message in capsys.readouterr().err
