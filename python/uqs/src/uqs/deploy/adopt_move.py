"""The moves `uqs target adopt --apply` makes on the server (deploy/adopt.py), and
what it does when one fails half-way.

`releases/` may be a link to a bigger disk, and there `mv` copies, then removes the
original. A disk that fills leaves GNU mv's half copy beside an original that is
whole; an original that cannot be removed leaves a whole copy beside what is left of
it. So nothing is ever moved over something that is still there, and a copy is
removed only when every path in it is still in the original."""

from __future__ import annotations

import shlex

#: Shell functions the two moves use. there PATH: something is there, a dangling link too.
#: spare COPY ORIGINAL: every path of COPY is in ORIGINAL, so ORIGINAL is whole - mv
#: removes nothing before it has copied everything. A path that cannot be read is not.
FUNCTIONS = (
    'there() { [ -e "$1" ] || [ -L "$1" ]; }; '
    'spare() { there "$2" || return 1; if [ -L "$1" ] || [ ! -d "$1" ]; then return 0; fi; '
    '( cd "$1" && find . -exec sh -c \'for p do [ -e "$0/$p" ] || [ -L "$0/$p" ] || exit 1; '
    'done\' "$2" {} + ) 2>/dev/null; }; '
)


def whole(release: str, new: str) -> str:
    """Move the directory `release` to `new`."""
    old, to = shlex.quote(release), shlex.quote(new)
    return (
        f"if ! mv {old} {to}; then "
        f"if ! there {to} || {{ spare {to} {old} && rm -rf {to}; }}; then "
        f"echo uqs: could not move {old} - it is unchanged >&2; "
        f"else echo uqs: could not move {old} whole - part of it may be only in {to}, and "
        "nothing was removed: put it together by hand >&2; fi; exit 1; fi"
    )


def contents(dest: str, new: str) -> str:
    """Move what `dest` holds, but what is not the release's, into the new directory
    `new`: every item, or none."""
    d, to = shlex.quote(dest), shlex.quote(new)
    return (
        f'mkdir {to} && for f in {d}/* {d}/.[!.]* {d}/..?*; do there "$f" || continue; '
        # a push's lock and staging are its own (#2980); the lock is ours now
        'case "${f##*/}" in releases|current|shared|deploy.lock|staging) continue ;; esac; '
        # one item that will not move puts back every one that did: never half adopted
        f'mv "$f" {to}/ || {{ left=; for g in {to}/* {to}/.[!.]* {to}/..?*; do '
        f'there "$g" || continue; o={d}/"${{g##*/}}"; '
        f'if there "$o"; then spare "$g" "$o" && rm -rf "$g"; else mv "$g" {d}/; fi || '
        'left="$left ${g##*/}"; done; '
        f'if [ -z "$left" ]; then rmdir {to}; rmdir {d}/releases 2>/dev/null; '
        f'echo "uqs: could not move $f - put back what had moved;" {d} is unchanged >&2; '
        f'else echo "uqs: could not move $f, nor put back:$left - each is in" {to}, and in part '
        f"may be in {d} too: nothing was removed, put them together by hand >&2; fi; "
        "exit 1; }; done"
    )
