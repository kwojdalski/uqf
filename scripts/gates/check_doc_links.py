#!/usr/bin/env python3
"""Check that every relative link and cross-reference in ``docs/`` resolves.

The gap this closes. ``check.py doc-references`` holds the prose to the q
functions it names; ``check.py declaration-reference`` holds the declaration
page to the declared keys; ``generate_*.py --check`` hold the generated
artifacts to their sources. Nothing held a *link* to anything. A page could
point at ``../guides/gone.md`` and every gate passed, because a path that
appears in no generated artifact has nothing to disagree with - the same
shape of hole that ``check.py doc-references`` was written to close for
function names.

WHY QUARTO RATHER THAN A REGEX. A regex over ``](...)`` finds a missing
file, and that is roughly half the problem. Quarto resolves the link the way
a reader's browser will: it follows ``.md`` to the page that document
actually becomes, understands a section anchor, and reports an unresolved
``@sec-`` cross-reference as well. Getting that right by hand means
reimplementing a markdown renderer, badly. The tree already renders under
Quarto - ``docs/_quarto.yml`` - so this asks the renderer.

WHAT QUARTO DOES NOT COVER, and why there is a second pass below. Quarto
resolves a link's TARGET FILE. It does not check the ``#fragment`` after it,
so ``stack.md#no-such-section`` renders without a murmur - measured, not
assumed. This tree leans on those fragments (30 of them, and ``guides/uqs.md``
alone has 18), and they are read on GitHub as often as in the rendered site.
So anchors are checked here, against GitHub's slug rules, because GitHub is
where these links are followed today.

WHY A WRAPPER AT ALL, rather than just running Quarto. Quarto reports both
failures as *warnings* and exits 0, and ``--fail-if-warnings`` does not
change that for these two (measured, on Quarto 1.10). A warning nobody fails
on is a warning nobody reads, so the exit code has to be manufactured here.

Quarto also names the broken target but not the file holding it, so this
tracks the ``[n/m] path`` progress line and attributes each warning to the
document being rendered when it appeared.

MISSING QUARTO IS A FAILURE, not a skip - with one deliberate exception.
``--allow-missing`` downgrades it to a warning, and the pre-commit hook
passes that flag: a q developer without Quarto should not be blocked from
committing. CI passes no flag, so there a missing Quarto is a hard error.
That asymmetry is the opposite of the contract-surface gate's, and for a
stated reason: hosted runners cannot have KDB-X, but installing Quarto is
one step. The environment that CAN enforce is the one that does.
"""

from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
DOCS = REPO / "docs"

#: Quarto colours its output; the progress line is unreadable without this.
ANSI = re.compile(r"\x1b\[[0-9;]*m")

#: "[ 3/31] guides/uqs.md" - the document every following warning belongs to.
#: Quarto right-aligns the index, so single digits carry a leading space. A
#: pattern without \s* silently matched only files 10 and up, which is worse
#: than not matching at all: warnings from the first nine were attributed to
#: whatever document preceded them.
PROGRESS = re.compile(r"^\[\s*\d+/\d+\]\s+(\S+)")

#: The two failures worth gating on. Quarto words them differently.
UNRESOLVED = re.compile(r"Unable to resolve (?:link target|crossref)[:]?\s*(\S+)", re.IGNORECASE)


def quarto() -> str | None:
    return shutil.which("quarto")


def render(exe: str, out_dir: str) -> tuple[int, list[str]]:
    """Render docs/ to `out_dir`, returning (code, clean lines).

    The caller normally supplies a temporary directory. CI keeps the checked
    build outside the checkout instead, for reuse and publication.
    """
    proc = subprocess.run(
        [exe, "render", "--output-dir", out_dir],
        cwd=DOCS,
        capture_output=True,
        text=True,
    )
    # Quarto redraws the progress line with a carriage return, so several
    # "[n/m] path" entries can share one "line". Without this split the
    # document count is short and - worse - a warning is attributed to
    # whichever document happened to end the line it was printed after.
    raw = (proc.stdout + "\n" + proc.stderr).replace("\r", "\n")
    return proc.returncode, [ANSI.sub("", line).strip() for line in raw.splitlines()]


def findings(lines: list[str]) -> list[tuple[str, str]]:
    """(document, unresolved target) for every warning Quarto emitted."""
    current = "<before any document>"
    out: list[tuple[str, str]] = []
    for line in lines:
        progress = PROGRESS.match(line)
        if progress:
            current = progress.group(1)
            continue
        hit = UNRESOLVED.search(line)
        if hit:
            out.append((current, hit.group(1)))
    return out


#: A markdown link with a fragment: [text](path/to/doc.md#some-anchor), or a
#: same-page [text](#some-anchor), whose empty path is the document itself.
#: Absolute URLs are left alone - they are not ours to verify. Same-page links
#: were left alone too, on the belief that Quarto checked them; it does not
#: (#1336), so a renamed heading broke every in-page link to it silently.
#: The destination may sit in angle brackets, `[x](<f.md#a>)`, which the path and the
#: anchor must not carry (#3542 SC-8).
ANCHOR_LINK = re.compile(
    r"\]\(<?(?!https?:)([^)\s#>]*)#([^)\s>]+)>?(?:\s+(?:\"[^\"]*\"|'[^']*'))?\s*\)"
)

#: The same link in reference style: `[text][id]` is read at its definition line,
#: `[id]: path.md#anchor`, with an optional title after it. Both forms went
#: unchecked beside the plain inline link (D12).
REFERENCE_DEFINITION = re.compile(
    r"^ {0,3}\[[^\]]+\]:[ \t]*<?(?!https?:)([^\s#>]*)#([^\s>]+)>?", re.MULTILINE
)

#: An ATX heading, and a setext heading's underline - the text line above it is
#: the heading. Fenced code and front matter are stripped first, so a
#: "# comment" inside a q block, or a `---` closing the YAML, is not one. The
#: setext form was claimed here and never matched, so a link to one failed (#3187).
HEADING = re.compile(r"^#{1,6}\s+(.*?)\s*#*$")
SETEXT = re.compile(r"^(?:=+|-+)\s*$")
#: A fence's opening line: three or more backticks or tildes, indented up to three
#: spaces. Its closer is the same character, at least as long, and nothing after
#: it. A `~~~` fence was not known, so a heading inside one gave an anchor (GATES-17).
FENCE_OPEN = re.compile(r"^ {0,3}(`{3,}|~{3,})")
#: An HTML comment, which renders nothing: a heading inside one is no anchor (#3542 SC-2).
HTML_COMMENT = re.compile(r"<!--.*?-->", re.DOTALL)
#: What ends a setext heading's text going up: a list item or a quote, after which the
#: paragraph above is a different block (indentation, unlike for the nearest line, continues it).
_PARA_BREAK = re.compile(r"^\s{0,3}(?:[-*+>]\s|>|\d+[.)]\s)")
FRONT_MATTER = re.compile(r"\A---\n.*?\n---\n", re.DOTALL)

#: What a setext underline's text line may not be: a list item, a quote or a
#: table row, after which `---` is a rule; or an indented code line.
_NOT_SETEXT_TEXT = re.compile(r"^(?:\s{4,}|\s*(?:[-*+>|]|\d+[.)])\s?)")

#: The documents whose links and headings are read: Markdown, and the Quarto
#: documents the site renders - a .qmd was never checked (#3187).
DOC_SUFFIXES = (".md", ".qmd")

#: An explicit id, as Quarto and Pandoc write it: "## Title {#sec-thing}".
EXPLICIT_ID = re.compile(r"\{#([^}\s]+)[^}]*\}\s*$")


def slug(heading: str) -> str:
    """GitHub's anchor for a heading, as github-slugger makes it (#2407).

    The heading's text as rendered - inline-code backticks, emphasis markers
    and link syntax gone, but a `_` inside code kept - lowercased, everything
    that is not a word character, a space or a hyphen dropped, then EACH space
    to a hyphen: `2 · The tickerplant` is `2--the-tickerplant`, not
    `2-the-tickerplant`. A repeated heading's number is `anchors_in`'s.
    """
    parts = re.split(r"(`[^`]*`)", heading)
    text = ""
    for i, part in enumerate(parts):
        if i % 2:
            text += part[1:-1]
            continue
        part = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", part)
        # `*` is punctuation and goes below anyway; `_` is a word character,
        # so only an emphasis `_` - one at a word's edge - is dropped here.
        text += re.sub(r"(?<!\w)_{1,2}([^_]+?)_{1,2}(?!\w)", r"\1", part)
    text = re.sub(r"[^\w\s-]", "", text.strip().lower())
    return text.replace(" ", "-")


def without_fences(text: str) -> str:
    """`text` with every fenced code block - its fences too - blanked line for
    line, by CommonMark's rule: a fence opened by backticks or tildes closes at
    a line of the same character, at least as long; an unclosed one runs to
    the end."""
    out: list[str] = []
    fence = ""
    for line in text.split("\n"):
        if fence:
            stripped = line.strip()
            if (
                stripped.startswith(fence)
                and set(stripped) == {fence[0]}
                and len(line) - len(line.lstrip(" ")) <= 3
            ):
                fence = ""
            out.append("")
        elif m := FENCE_OPEN.match(line):
            if m.group(1)[0] == "`" and "`" in line[m.end() :]:
                out.append(line)  # backticks in a backtick info string: inline code
                continue
            fence = m.group(1)
            out.append("")
        else:
            out.append(line)
    return "\n".join(out)


def headings(text: str) -> list[str]:
    """Every heading's text, ATX or setext, in document order."""
    text = without_fences(FRONT_MATTER.sub("", text))
    # blanked line for line, so what follows a comment keeps its place
    lines = HTML_COMMENT.sub(lambda m: re.sub(r"[^\n]", "", m.group()), text).splitlines()
    out: list[str] = []
    for i, line in enumerate(lines):
        if atx := HEADING.match(line):
            out.append(atx.group(1))
        elif (
            i
            and SETEXT.match(line)
            and lines[i - 1].strip()
            and not HEADING.match(lines[i - 1])
            and not SETEXT.match(lines[i - 1])
            and not _NOT_SETEXT_TEXT.match(lines[i - 1])
        ):
            # a setext heading is the whole paragraph above its underline (#3542 SC-7)
            para = [lines[i - 1].strip()]
            j = i - 2
            while (
                j >= 0
                and lines[j].strip()
                and not HEADING.match(lines[j])
                and not SETEXT.match(lines[j])
                and not _PARA_BREAK.match(lines[j])
            ):
                para.insert(0, lines[j].strip())
                j -= 1
            out.append(" ".join(para))
    return out


def anchors_in(path: Path) -> set[str]:
    """Every anchor a page's headings give it: an explicit `{#id}` - which
    REPLACES the slug, as Quarto and Pandoc give it (GitHub, which shows the
    `{#id}` as text, gives neither the slug nor the id) - and otherwise the
    GitHub slug, numbered `-1`, `-2` for a repeat, in document order."""
    found: set[str] = set()
    slugs: set[str] = set()
    for raw in headings(path.read_text(encoding="utf-8")):
        explicit = EXPLICIT_ID.search(raw)
        if explicit:
            found.add(explicit.group(1))
            continue
        base = anchor = slug(raw)
        n = 0
        while anchor in slugs:
            n += 1
            anchor = f"{base}-{n}"
        slugs.add(anchor)
        found.add(anchor)
    return found


def broken_anchors(docs: Path = DOCS) -> list[tuple[str, str]]:
    """(document, "target#anchor") for every fragment that resolves to no
    heading in the document it points at - "#anchor" alone for a same-page
    link."""
    out: list[tuple[str, str]] = []
    cache: dict[Path, set[str]] = {}
    for doc in sorted(p for p in docs.rglob("*") if p.suffix in DOC_SUFFIXES):
        if "_site" in doc.parts:
            continue
        # a link written inside a fence is code, not a link (GATES-17)
        text = without_fences(doc.read_text(encoding="utf-8"))
        for target, anchor in (*ANCHOR_LINK.findall(text), *REFERENCE_DEFINITION.findall(text)):
            dest = (doc.parent / target).resolve() if target else doc.resolve()
            if dest.is_dir():  # `dir/#a` is the directory's own page (#3542 SC-8)
                dest = next(
                    (
                        dest / n
                        for n in ("index.qmd", "index.md", "README.md")
                        if (dest / n).is_file()
                    ),
                    dest,
                )
            if dest.suffix not in DOC_SUFFIXES or not dest.is_file():
                continue  # a missing FILE is Quarto's finding, not this one
            if dest not in cache:
                cache[dest] = anchors_in(dest)
            if anchor not in cache[dest]:
                out.append((str(doc.relative_to(docs)), f"{target}#{anchor}"))
    return out


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument(
        "--output-dir",
        type=Path,
        help="keep the validated site here instead of deleting a temporary render",
    )
    ap.add_argument(
        "--allow-missing",
        action="store_true",
        help="warn instead of failing when Quarto is not installed",
    )
    args = ap.parse_args(argv)

    exe = quarto()
    if exe is None:
        if args.allow_missing:
            print(
                "check_doc_links: quarto is not installed, so the links in docs/ "
                "were NOT checked. Install it from https://quarto.org to run this "
                "locally; CI checks them on every push.",
                file=sys.stderr,
            )
            return 0
        print(
            "check_doc_links: quarto is not installed. Install it from "
            "https://quarto.org, or pass --allow-missing to downgrade this to "
            "a warning.",
            file=sys.stderr,
        )
        return 1

    with tempfile.TemporaryDirectory(prefix="uqf-doclinks-") as temporary:
        out_dir = str(args.output_dir.resolve()) if args.output_dir else temporary
        code, lines = render(exe, out_dir)
        broken = findings(lines) + broken_anchors()
        rendered = sum(1 for line in lines if PROGRESS.match(line))

    if code != 0 and not broken:
        print("check_doc_links: quarto render failed:", file=sys.stderr)
        print("\n".join(lines[-25:]), file=sys.stderr)
        return 1

    if broken:
        print(
            f"{len(broken)} unresolved link(s) or cross-reference(s) in docs/:\n",
            file=sys.stderr,
        )
        for doc, target in broken:
            print(f"  docs/{doc}: {target}", file=sys.stderr)
        print(
            "\nEach one is a link a reader follows to nothing. Fix the path, or "
            "the anchor, or delete the link.",
            file=sys.stderr,
        )
        return 1

    print(
        f"check_doc_links: {rendered} document(s) rendered, every link target and "
        f"section anchor in docs/ resolves"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
