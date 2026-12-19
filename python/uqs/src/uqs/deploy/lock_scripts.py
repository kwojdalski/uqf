"""The shell scripts the deploy lock runs on the server (deploy/lock.py, #867):
reading its holder and heartbeat, breaking it, fencing a destructive step,
beating, and releasing it. Each is formatted with already-quoted values."""

#: The heartbeat in seconds, in $hb, or empty when nothing is readable. One
#: that is no number - truncated by a beat's `date +%s >` not yet written, or
#: whose write failed (a full disk) - is read as its file's time, that beat's;
#: a lock from before #867, with none, as the directory's (BSD `stat -f %m`).
HEARTBEAT = (
    r"""hb=$(cat {lock}/heartbeat 2>/dev/null || true); case "$hb" in ''|*[!0-9]*) """
    r"""hb=$(for f in {lock}/heartbeat {lock}; do [ -e "$f" ] && """
    r"""{{ stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null; }} && break; done """
    r"""|| true);; esac"""
)

#: What a lock holds, as name=value lines, then `age` - seconds since its last
#: beat on the server's clock (the directory's age for a lock without one).
#: `owner_sum` is the owner file's checksum, empty when it has none: what a
#: break compares again before it removes the lock. Prints nothing when there
#: is no lock.
INFO = r"""
if [ -d {lock} ]; then
  {{ cat {lock}/owner 2>/dev/null || true; }} | tail -n +2
  echo "owner_sum=$( {{ cksum < {lock}/owner; }} 2>/dev/null || true)"
  {heartbeat}
  case "$hb" in ''|*[!0-9]*) echo "age=unknown";; *) echo "age=$(( $(date +%s) - hb ))";; esac
fi
"""

#: Remove the lock only while its owner file's checksum is still {judged}
#: and its last beat, on the server's clock, is still {limit}s old or more;
#: otherwise print `kept=` and why. Nothing to say when it is already gone.
#: It is judged where it stands, so a holder that is still beating never finds
#: its lock gone (its BEAT or GUARD would read that as LockLost); only a lock
#: judged stale is moved aside - one atomic step - and judged again there, so a
#: second break cannot remove the live lock a first one has just taken.
#: {heartbeat} is HEARTBEAT formatted with lock='"$1"'.
BREAK = r"""
judge() {{
  {heartbeat}
  if [ "$( {{ cksum < "$1"/owner; }} 2>/dev/null || true)" != {judged} ]; then
    echo "it changed hands since it was judged"
  else
    case "$hb" in
      ''|*[!0-9]*) echo "its age cannot be read";;
      *) if [ $(( $(date +%s) - hb )) -lt {limit} ]; then echo "it beat again"; fi;;
    esac
  fi
}}
if [ -d {lock} ]; then
  keep=$(judge {lock})
  if [ -n "$keep" ]; then echo "kept=$keep"
  else
    aside={lock}.broken.$$
    if mv {lock} "$aside" 2>/dev/null; then
      keep=$(judge "$aside")
      if [ -z "$keep" ]; then rm -rf "$aside"
      else
        echo "kept=$keep"
        if [ -e {lock} ]; then rm -rf "$aside"; else mv "$aside" {lock}; fi
      fi
    fi
  fi
fi
"""

#: First line of a destructive step's script: go on only while {lock}/owner
#: is still {owner}, this run's record (#2978).
GUARD = (
    r"""[ "$(cat {lock}/owner 2>/dev/null || true)" = {owner} ] || """
    r"""{{ echo "{marker} $(head -n 1 {lock}/owner 2>/dev/null || echo none)"; exit {code}; }}"""
)

#: Refresh the heartbeat only while {lock}/owner is still {owner}.
BEAT = r"""
if [ "$(cat {lock}/owner 2>/dev/null || true)" != {owner} ]; then
  echo "{marker} $(head -n 1 {lock}/owner 2>/dev/null || echo none)"
else date +%s > {lock}/heartbeat; fi
"""

#: Remove the lock only while its owner file still holds {owner}, this run's
#: record; otherwise print `kept=` and the holder's first line.
RELEASE = r"""
if [ "$(cat {lock}/owner 2>/dev/null || true)" = {owner} ]; then rm -rf {lock}
elif [ -d {lock} ]; then echo "kept=$(head -n 1 {lock}/owner 2>/dev/null || echo unknown)"; fi
"""
