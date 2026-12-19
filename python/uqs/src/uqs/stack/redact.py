"""Masking secrets in text that is about to be printed or logged.

Every front end that echoes an error from somewhere a credential travels -
ssh output in `uqs deploy`, a driver's login error in a live source check -
masks it here first, so there is one list of what counts as a secret, and one
rule for where it sits in text (connector/attach_output.py calls this too).

The q side masks the same names: .qetl.source.secret_keys in
src/etl/core/source_credentials.q, the list sources.csv is validated with and
the live check redacts with (#2334). python/uqs/tests/test_live_check.py
holds the two lists equal, and source_settings validates with this one.
"""

from __future__ import annotations

import re

#: Setting names whose values are secrets, lower case.
SECRET_KEYS = (
    "pwd",
    "password",
    "passwd",
    "secret",
    "token",
    "apikey",
    "api_key",
    "accesskey",
    "access_key",
    "key",
)

#: Keys that hold a file path although they name a key (`.qetl.source.path_keys`).
PATH_KEYS = ("sslkey", "ssl_key", "keyfile", "key_file")

#: A key whose name ENDS in one of SECRET_KEYS, ignoring case: PWD, client_secret,
#: a driver's Auth_AccessToken (#3244). Not one that merely holds a secret word:
#: matching anywhere in the key masked the word after write_keyed:,
#: required_keys:, keys:, tokens: or keyword= in an ordinary diagnostic (#3389).
#: Which settings ARE secrets stays is_secret_key's rule, as q's. A quoted key's
#: closing quote may sit before the = or : (JSON) (#2516). A value runs to the
#: next whitespace - or, quoted, to its closing quote; or, ODBC {}-quoted, to
#: its closing } (where ; and spaces are data and }} is an escaped }) - or to
#: the line's end when it is never closed.
_SECRETISH = re.compile(
    r"(?i)(?<![A-Za-z0-9_])([A-Za-z0-9_]*?(?:"
    + "|".join(sorted(SECRET_KEYS, key=len, reverse=True))
    + r"))([\"']?)\s*(?:=>|:=|[=:])\s*"
    r"(?:\{(?:[^}\n]|\}\})*\}?|\"(?:[^\"\\\n]|\\.)*\"?|'[^'\n]*'?|\S+)"
)

#: The password of an IPC address, TorQ's [:]host:port:user:password - q's
#: `.qetl.source.redact` masks it too - and of a URL's //user:password@ (#3389).
#: Two shapes that are not addresses are left alone (#3501): an ISO time with an offset
#: (`2026-12-11T15:58:10+00:00`) and a source position (`lib.q:12:34:oops`). Only those:
#: a user that merely starts with a digit is still a user, and its password is masked.
_HPUP = re.compile(
    r"((?<![\w.\-/])(?!\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?[+-]\d\d:\d\d)"
    r"(?![\w.\-]+\.(?:q|k|py|sh|ts|tsx):\d+:\d+:)"
    r"[\w.\-]+:\d+:[^:\s\"'@/]+):(?:[^\s,;\"'\])]|,(?![\w.\-]+:\d+:))+"
)
#: The userinfo ends at the LAST @ before the path, so a password may hold one (UQS-6).
#: The user may be empty, as in redis://:secret@host, as .qetl.source.redact allows.
_URL = re.compile(r"(//[^:/\s@]*):[^/\s]+@")
#: A command-line flag whose NEXT word is the secret: `--password hunter2` (UQS-8).
_FLAG = re.compile(
    r"(?i)(?<![\w-])(--[\w-]*?(?:"
    + "|".join(w.replace("_", "[-_]") for w in sorted(SECRET_KEYS, key=len, reverse=True))
    + r"))[ \t]+(?!-)(?:\"(?:[^\"\\\n]|\\.)*\"?|'[^'\n]*'?|\S+)"
)


def is_secret_key(key: str) -> bool:
    """Does a setting's key hold a secret name - one of SECRET_KEYS anywhere
    in it, ignoring case? `.qetl.source.is_secret_key`."""
    return key.lower() not in PATH_KEYS and any(word in key.lower() for word in SECRET_KEYS)


def redact(text: str, *secrets: str, mask: str = "<redacted>") -> str:
    """`text` with every secret-shaped assignment, IPC address password and URL
    password masked, and each of `secrets` - a credential known to the caller -
    wherever it appears. `mask` is what each is replaced with."""
    for secret in sorted((s for s in secrets if s), key=len, reverse=True):
        text = text.replace(secret, mask)
    text = _URL.sub(rf"\1:{mask}@", _HPUP.sub(rf"\1:{mask}", text))
    text = _FLAG.sub(lambda m: f"{m.group(1)} {mask}", text)
    return _SECRETISH.sub(lambda m: f"{m.group(1)}{m.group(2)}={mask}", text)
