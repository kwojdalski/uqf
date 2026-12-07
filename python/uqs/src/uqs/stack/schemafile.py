"""stp1's `-schemafile`, repointed at the generated schema whatever its spelling.

stp1 loads its schema through `-schemafile` in process.csv's `extras`, and the
stack points it at the generated copy in TORQDATA (vendored database.q plus this
tree's tables) instead of TORQAPPHOME's own file. torq.sh runs the field
through envsubst, so `${TORQAPPHOME}/database.q` and `$TORQAPPHOME/database.q`
name one file; a literal replace of only the first left a site pack spelling
the second on its own schema, without a single uqf table and without a word
(#3390). A `-schemafile` naming any other file is refused by name rather than
started on the wrong schema; a row with no `-schemafile` is left as it is.
"""

from __future__ import annotations

import re

from uqs.paths import UqsError

#: `-schemafile` naming TORQAPPHOME's database.q, in either envsubst spelling.
_VENDORED_SCHEMA = re.compile(
    r"(-schemafile\s+)(?:\$\{TORQAPPHOME\}|\$TORQAPPHOME)/database\.q(?=\s|$)"
)

#: Where the generated schema is written.
GENERATED_SCHEMA = "${TORQDATA}/database.q"


def repointed_schemafile(extras: str, source: object) -> str:
    """stp1's `extras` with its `-schemafile` pointed at GENERATED_SCHEMA -
    refused, naming `source`, when a `-schemafile` names another file.

    @param extras: stp1's process.csv `extras` field
    @param source: the process.csv it came from, for the refusal
    @return: the field with the schema file replaced
    @eg: repointed_schemafile("-schemafile $TORQAPPHOME/database.q -x 1", "p.csv")
         -> "-schemafile ${TORQDATA}/database.q -x 1"
    """
    words = extras.split()
    if GENERATED_SCHEMA in words or "-schemafile" not in words:
        return extras
    repointed, count = _VENDORED_SCHEMA.subn(rf"\g<1>{GENERATED_SCHEMA}", extras)
    if count != words.count("-schemafile"):
        raise UqsError(
            f"{source}: stp1's extras {extras!r} give a -schemafile other than "
            "${TORQAPPHOME}/database.q, so stp1 cannot be pointed at the generated "
            "schema with this tree's tables"
        )
    return repointed
