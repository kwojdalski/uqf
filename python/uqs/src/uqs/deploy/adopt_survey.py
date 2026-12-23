"""The read-only shell script `uqs target adopt` runs on the server (deploy/adopt.py)."""

from __future__ import annotations

import shlex

from uqs.deploy import launch

#: Where a uqf checkout's own environment file is, as `uqs` writes it.
SETENV = "output/uqs/setenv.sh"
DEPLOY_ENV = "deploy.env"
VENV_PYTHON = ".venv/bin/python"
#: What a Python must import to run the release's uqs.
IMPORT = "import uqs.cli"


def survey_script(dest: str, release: str, python: str | None, env_file: str | None) -> str:
    """The read-only shell text that reports, one key=value per line, what
    adopting `release` under `dest` would find."""
    q = shlex.quote
    return f"""
dest={q(dest.rstrip("/"))}; rel={q(release.rstrip("/") or "/")}
py_flag={q(python or "")}; env_flag={q(env_file or "")}
rp() {{ cd "$1" 2>/dev/null && pwd -P || printf %s "$1"; }}  # a path, resolved when it exists
if [ -L "$dest/current" ]; then
  echo "current=$(readlink "$dest/current")"
  R=$(cd "$dest/current" 2>/dev/null && pwd -P) || R="$dest/current"
else
  echo "current="; R=$(rp "$rel")
fi
echo "release_dir=$R"; echo "dest_real=$(rp "$dest")"; echo "requested=$(rp "$rel")"
echo "releases_real=$(rp "$dest/releases")"; [ -L "$rel" ] && echo given_link=1
# a file by its resolved directory; its own name is never followed (a venv's python is a link)
fp() {{ printf %s "$(rp "${{1%/*}}/")/${{1##*/}}"; }}
[ -d "$R" ] && echo exists=1 || echo exists=0
[ -f "$R/{launch.SOURCE_DIR}/uqs/__main__.py" ] && echo is_uqf=1 || echo is_uqf=0
[ -x "$R/.venv/bin/uqs" ] && [ -r "$R/{DEPLOY_ENV}" ] && echo pushed=1 || echo pushed=0
env=
if [ -n "$env_flag" ]; then
  [ -r "$env_flag" ] && env=$env_flag
  echo env_source=--launch-env-file
elif [ -r "$R/{DEPLOY_ENV}" ]; then env="$R/{DEPLOY_ENV}"; echo "env_source={DEPLOY_ENV}"
elif [ -r "$R/{SETENV}" ]; then env="$R/{SETENV}"; echo "env_source={SETENV}"
else echo env_source=
fi
echo "env_file=$env"; [ -n "$env" ] && echo "env_real=$(fp "$env")"
[ -n "$env" ] && grep -F -e "$R" -e "$rel" -e "$dest" "$env" | head -100 | sed 's/^/env_line=/'
probe() {{
  ( cd "$R" 2>/dev/null || exit 0
    if [ -n "$env" ]; then set -a; . "$env" >/dev/null 2>&1 </dev/null; set +a; fi
    p=$2
    case $p in /*) ;; *) p=$(command -v "$p" 2>/dev/null) ;; esac
    if [ -z "$p" ] || [ ! -x "$p" ]; then echo "probe=$1|$2|||missing|not an executable"; exit 0; fi
    rpy=$(fp "$p")
    out=$(PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$R/{launch.SOURCE_DIR}" \\
      "$p" -B -c {q(IMPORT)} 2>&1 </dev/null)
    if [ $? -eq 0 ]; then echo "probe=$1|$2|$p|$rpy|ok|"
    else echo "probe=$1|$2|$p|$rpy|fails|$(printf %s "$out" | tail -n 1)"; fi )
}}
[ -n "$py_flag" ] && probe --launch-python "$py_flag"
[ -e "$R/{VENV_PYTHON}" ] && probe release "$R/{VENV_PYTHON}"
probe PATH python3
"""
