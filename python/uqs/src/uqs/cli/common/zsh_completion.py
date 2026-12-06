"""Make `--install-completion` write a zsh script that completes on the FIRST tab.

Typer generates a `#compdef uqs` file whose body does not complete anything:

    _uqs_completion() { eval $(... uqs) }
    compdef _uqs_completion uqs

A `#compdef` file IS the completion function for the command - zsh autoloads
it and runs the body to get candidates. Typer's body only *defines* a helper
and re-registers it, so the first TAB in every new shell produces nothing and
rebinds `uqs`; the second TAB is the one that completes. Measured: one TAB
printed no candidates, two printed all 40 process names.

The fix is to have the body run the completion directly. Same protocol, same
environment variables, one less round trip:

    eval $(... uqs)

Only the file `--install-completion` writes to `~/.zfunc/_uqs` gets this body.
`--show-completion` prints Typer's own script unchanged: that output is meant
to be `source`d (or `eval`ed) into a shell, where the define-and-register body
is right and a bare `eval $(...)` would run once, outside completion, and
register nothing (#3247).

So `install_zsh` is wrapped: for the length of its call it sees our template
in `_completion_scripts`, the dict `get_completion_script` looks the shell up
in, and Typer's own template is restored after. Rebinding the module-level
`COMPLETION_SCRIPT_ZSH` alone does nothing: the dict captured the original
string when the module was imported.

This reaches into private Typer names, which is why `test_zsh_completion.py`
asserts the template we replace still looks like the one we expect. If a
Typer upgrade changes it, that test fails rather than this silently
reinstating the wasted TAB.
"""

from __future__ import annotations

import functools
from collections.abc import Callable
from pathlib import Path

from typer import _completion_shared

#: What the installed file's body must do: complete, rather than register something that does.
COMPLETION_SCRIPT_ZSH = (
    "\n#compdef %(prog_name)s\n\n"
    # One emitted line, split here only to stay inside the line-length gate.
    'eval $(env _TYPER_COMPLETE_ARGS="${words[1,$CURRENT]}" '
    "%(autocomplete_var)s=complete_zsh %(prog_name)s)\n"
)


def _first_tab_install(install: Callable[..., Path]) -> Callable[..., Path]:
    """`install`, Typer's `install_zsh`, writing the first-TAB body to `~/.zfunc`."""

    @functools.wraps(install)
    def first_tab(*, prog_name: str, complete_var: str, shell: str) -> Path:
        scripts = _completion_shared._completion_scripts
        typer_own = scripts["zsh"]
        scripts["zsh"] = COMPLETION_SCRIPT_ZSH
        try:
            return install(prog_name=prog_name, complete_var=complete_var, shell=shell)
        finally:
            scripts["zsh"] = typer_own

    return first_tab


#: The wrapper installed, so a second patch does not wrap it again.
_installed: list[Callable[..., Path]] = []


def patch_zsh_completion_script() -> None:
    """Point Typer's zsh installer at the first-TAB script.

    Called for its side effect at CLI start. Idempotent, and deliberately
    silent: a completion script that is one TAB slower is not worth failing
    `uqs start` over, so a Typer that no longer exposes the names is left
    alone and the test is what reports it.
    """
    install = getattr(_completion_shared, "install_zsh", None)
    scripts = getattr(_completion_shared, "_completion_scripts", None)
    if not (callable(install) and isinstance(scripts, dict) and "zsh" in scripts):
        return
    if _installed and install is _installed[0]:
        return
    _installed[:] = [_first_tab_install(install)]
    _completion_shared.install_zsh = _installed[0]  # ty: ignore[invalid-assignment]
