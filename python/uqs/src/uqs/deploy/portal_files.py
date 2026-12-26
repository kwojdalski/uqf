"""Which files a config push names (portal_push.py): a folder's, and what its links lead to."""

from __future__ import annotations

import os
from collections.abc import Iterable, Iterator
from pathlib import Path

from uqs.paths import UqsError


def expand(paths: Iterable[Path]) -> list[tuple[Path, str, str]]:
    """(file, path below the destination, why it cannot be sent or "") for every file
    named and every file under every folder named, a folder's files under the name it was
    given by - as the browser's folder upload and drop keep them. Sorted within a folder.
    A link to a file is followed wherever it points (the plan shows where, Item.link), one to
    a folder only inside the folder pushed; any other is listed with the reason, never left
    out in silence."""
    picked: list[tuple[Path, str, str]] = []
    for given in paths:
        if given.is_dir():
            name = given.name if given.name not in ("", "..") else given.resolve().name
            picked += _files(given, name, given.resolve(), (given.resolve(),))
        elif given.is_file():
            picked.append((given, given.name, ""))
        else:
            raise UqsError(f"{given}: no such file or folder - nothing was sent")
    return picked


def _files(
    folder: Path, below: str, top: Path, within: tuple[Path, ...]
) -> Iterator[tuple[Path, str, str]]:
    """`expand`'s entries of one folder of the push `top`, met inside the folders `within`."""
    try:
        entries = sorted(folder.iterdir())
    except OSError as exc:
        yield folder, below, f"a folder that cannot be read: {exc.strerror or exc}"
        return
    for path in entries:
        relative = f"{below}/{path.name}"
        to = path.resolve()
        if path.is_file():
            yield path, relative, ""
        elif path.is_dir() and not (problem := _link_problem(path, to, top, within)):
            yield from _files(path, relative, top, (*within, to))
        elif path.is_dir():
            yield path, relative, problem
        elif path.is_symlink():
            yield path, relative, f"a link to {os.readlink(path)}, which does not exist"


def _link_problem(path: Path, to: Path, top: Path, within: tuple[Path, ...]) -> str:
    """Why the folder at `path` is a link that is not followed to `to`; "" for one that is, and
    for a folder. Folders are told apart as the file system does, whatever case spells them."""
    if not path.is_symlink():
        return ""
    if not any(up.samefile(top) for up in (to, *to.parents)):
        return f"a link to a folder outside this one, {to}: name that folder to push it"
    if any(to.samefile(up) for up in within):
        return f"a link to {to}, a folder it is in"
    return ""
