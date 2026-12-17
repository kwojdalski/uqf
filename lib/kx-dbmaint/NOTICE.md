# kx-dbmaint - vendoring notice

Vendored from https://github.com/KxSystems/dbmaint at the tag `4.0.0`, commit
`45ceda1593ab702d2f1103e08605b0c597cc5a10` (released 2026-12-14), paths
`dbmaint.q` and its documentation `docs/reference.md`. It replaces the earlier
copy of `utils/dbmaint.q` from KxSystems/kdb, which KX moved here and rewrote as
a KDB-X module. Distributed under the Apache License 2.0; the full text is at
`lib/kx-dbmaint/LICENSE-kx-kdb` (upstream's `LICENSE` at the same commit,
renamed to match this tree's other vendored licences). Upstream carries no
separate NOTICE file; this one records the provenance. Nothing else in the
repository was copied (upstream's `test.q` needs the `kx.test` and `kx.datagen`
modules, which are not vendored).

## What was copied

| File               | Upstream            | git blob                                   |
| ---                | ---                 | ---                                        |
| `dbmaint.q`        | `dbmaint.q`         | `8a96b7959ed192c576b6352e3b4e8bf79b3a4f06` |
| `reference.md`     | `docs/reference.md` | `ecde9866aa557424fdcfc59dd4d67dafa2eddee2` |
| `LICENSE-kx-kdb`   | `LICENSE`           | `8dada3edaf50dbc082c9a125058f25def75e625a` |

All three are byte-for-byte upstream (`git hash-object` reproduces the blob
ids above). Nothing was edited, reformatted or renamed other than the licence
and `reference.md`, which sits beside the module instead of under `docs/`.

## Why

`scripts/hdb/fill.q` and `scripts/hdb/alter.q` repair and change a historical
HDB. They decide what to change - the declared schema, the consistency of the
partitions, the journal and its undo, the `--map` value mapping - and dbmaint
writes it, in an order that leaves the database loadable if the process stops
part way (#1423, #3600). Used from the module: `addCol` (fill), `reorderCols`,
`renameCol`, `setAttr`, `rmAttr`, `fnCol` and `plan` (alter). The scripts'
headers list what stays their own, and why.

## Loading

dbmaint is a KDB-X module, loaded with `use` by name: the scripts put this
directory on the module search path (`.Q.m.SP`) and `use`dbmaint`, so the copy
of the tree they run from is the one they load. It needs `kx.os`, which PeachQ
carries and KDB-X 5 carries when installed with it; without it the scripts
refuse, saying what to install. Its logger is set with `setLogger`, so
`kx.log` is never needed.

## Distribution

Apache 2.0 asks that its licence travel with redistributed copies. Release
artifacts (`uqs deploy build`) normally exclude everything under `lib/`; this
directory is the one exception (`uqs.deploy.payload`), so a release carries
`dbmaint.q`, `reference.md`, `LICENSE-kx-kdb` and this notice, and the repair
scripts load offline from it.

## Not the TorQ copy

`lib/torq/tests/dataaccess/queryorder/hdb/dbmaint.q` is an unrelated fixture
inside the vendored TorQ tree: unmodified, and loaded by nothing here.
