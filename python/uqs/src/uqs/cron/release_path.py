"""A crontab line on a deployed server follows `<dest>/current`, never one release.

`uqs deploy push` and `rollback` move `current` from one `<dest>/releases/<id>` to another
and `prune` removes old ones. A line naming the release that wrote it went on running that
release's uqs beside the new one's stack, and never ran again once it was pruned.
"""

from __future__ import annotations

from collections.abc import Sequence
from pathlib import Path


def through_current(repo: Path, uqs: str | Sequence[str]) -> tuple[Path, list[str]]:
    """`repo` and the `uqs` words as a crontab line names them: through `<dest>/current` when
    `repo` is a release - a directory of the `releases/` that `<dest>/current` links into -
    else as given."""
    words = [uqs] if isinstance(uqs, str) else list(uqs)
    current = repo.parent.parent / "current"
    if repo.parent.name != "releases" or not current.is_symlink():
        return repo, words
    if current.resolve().parent != repo.parent.resolve():
        return repo, words

    def followed(word: str) -> str:
        path = Path(word)
        if not path.is_absolute():
            return word
        path = path.parent.resolve() / path.name  # the file itself may link out: .venv's python
        return str(current / path.relative_to(real)) if path.is_relative_to(real) else word

    real = repo.resolve()
    return current, [followed(w) for w in words]
