# Connecting

## Querying a process

`uqs query` runs a q expression on a running process. Name the process, or give
its `--port`. With no process it asks the gateway, `gateway1`. With no
expression it opens an interactive session.

```bash
uqs query rdb1 "select from trade"             # rdb1 directly, as typed
uqs query 'select from trade where sym=`EURUSD' # .gw.syncexecj[...;`rdb`hdb;join]
uqs query "select from trade" --servers hdb    # history only
uqs query "tables[]" --no-gateway              # the gateway's own tables[]
uqs query                          # a session on gateway1, every line routed
uqs query rdb1                     # qcon localhost:6052:admin:admin, under rlwrap if installed
```

In a session, `\\`, `exit` or Ctrl-D leaves, and Ctrl-C drops the line being
typed. A session on a process needs `qcon`, which ships with kdb+. Results print
as q's console prints them. `--render kola`, or `UQS_QUERY_RENDER=kola` for
every call, shows a table as a Polars DataFrame and the rest as Python objects.

`uqs query` and `uqs schema` log in as `admin:admin`, the placeholder demo
credential that works on every process. For another login, give `--user` and put
the password in a variable whose name `--password-env` takes. Never put a
password on the command line, where `ps` and shell history show it.

```bash
read -rs Q_PW && export Q_PW
uqs query rdb1 "count trade" --user ops --password-env Q_PW
```

### Through the gateway

The gateway holds no tables of its own, so `uqs` routes what you send it. The
expression runs on the RDB and HDB through TorQ's `.gw.syncexecj`, and their
results are joined: tables are appended with every column kept (the HDB's carry
`date`, the RDB's do not), and lists are concatenated. An answer that is one
atom, dictionary or keyed table per server - `count trade`,
`select count i by sym from trade` - is a per-server aggregate that no join can
combine for every query, so the gateway refuses it. Ask one server
(`--servers rdb`, `--servers hdb`) or the process (`uqs query rdb1 ...`), or
return a plain table and total it yourself. `--servers` names other process
types. Three things are not routed:

- A `.gw.*` call of your own and a `\` system command are sent as typed.
- An in-place change is refused, because routed it would change the RDB's live
  data. That is an `update` or `delete` from a table named with a backtick,
  `` `trade upsert ... `` (or `insert`, `set`) and the functional
  `` ![`trade;...] ``, and an assignment at the start of a statement -
  `trade:...`, `trade,:...` - or a `trade::...` anywhere. The copy form,
  `update ... from trade`, a column's name in a select and a local inside a
  lambda are routed. To change a table, name its process (`uqs query rdb1 ...`).
- With `--no-gateway`, the gateway gets exactly what you typed.

## A deployed target, from here

`uqs query --tunnel NAME` queries a target declared in `deploy_targets.toml`
from this machine. `uqs` opens an ssh tunnel for the call and closes it
afterwards.

```bash
uqs --runtime peachq-etl query --tunnel dev 'tables[]'               # the gateway, routed
uqs --runtime peachq-etl query --tunnel dev rdb1 'tables[]'          # rdb1, as typed
uqs query --tunnel dev --port 7052 'tables[]'                        # a port on the target
```

The port of PROC (or of the gateway) comes from the target's deployed release,
under the `--runtime` given here. This checkout's ports do not apply.
`uqs --target NAME query ...` is a different command. It runs `uqs query` [on
the server](deploy.md#driving-a-deployed-release-from-your-machine), and giving
both `--target` and `--tunnel` is refused.

### A standing tunnel

For a tunnel that stays open while you work, `uqs target tunnel plan` prints the
processes it forwards and the ssh command that opens it.
`uqs target tunnel check` then tests each forward.

```bash
uqs target tunnel plan prod                        # every rdb, hdb, wdb and gateway
uqs target tunnel plan prod rdb1 hdb1 --local rdb1:7002 --json
uqs target tunnel check prod --password-env PROD_Q_PASSWORD
```

A local port is the remote port plus `--local-offset` (10000) unless
`--local PROC:PORT` names one. The check reports the first layer that fails for
each endpoint: `ssh`, `unreachable` (nothing listens on the remote port),
`auth_refused`, `identity_mismatch` (another process answered), `not_ready` (a
gateway has no active server) or `local_bind` (the local port is taken, even by
a tunnel to the same process on another target).

On a target in inspection mode, each mapping's command is `uqs schema --tunnel`
rather than `uqs query --tunnel`, which inspection mode refuses.

Each endpoint that passes is recorded in `tunnel_checks.json`, beside
`deploy_targets.toml`. The plan then marks each mapping `verified`, `stale`
(checked more than an hour ago, or for other ports) or `unverified`.

## MCP server

`uqs-mcp` exposes the CLI as MCP tools, for an MCP client to drive the stack.
Point the client's server command at this (stdio transport):

```bash
uv run uqs-mcp
```

Every CLI command is a tool, named after it: `uqs_start` is `uqs start`,
`uqs_job_backfill` is `uqs job backfill`, and `uqs_data_alter` is
`uqs data alter`. The tools are derived from the CLI's command tree, so a new
command is a tool without anything to write. A tool takes its command's options
spelled as identifiers: `base_port` is `--base-port`, `password_env` is
`--password-env`, and a range is `range_from`/`range_to` for `--from`/`--to`.
Every tool also takes `runtime`, the CLI's global `--runtime`. Each parameter's
description is its option's `--help` text, and a DURATION option such as `last`
or `timeout` takes a JSON number of seconds as well as text like `"5m"`.

A call runs the command with `--json` and returns its document. A non-zero exit
that is an outcome, such as no work (6), comes back as `exit_code`. A failure is
`{"ok": false, "error": "..."}`, marked as an error, with every line of a
multi-line refusal. A call the client cancels stops its command, and one that
runs past `UQS_MCP_TIMEOUT_SECONDS` (an hour unless set) is stopped and refused.

A tool whose command asks before it changes something is a preview unless
`confirm=true`. Without it, the tool passes `--dry-run`, or leaves `--apply`
out. With it, it passes `--yes`, and `--apply` where the command has one.
`uqs_deploy_push` and `uqs_deploy_rollback` follow the same rule, because they
change a server. Show the preview to the user before confirming.

A tool returns one result, so `--follow`, `--interactive` and `logs --multitail`
are not offered. `uqs_query` requires `expr`, since without one the CLI opens a
session. `exec` and `target shell` are not tools, and neither is the global
`--target`. Tools whose command declares it changes nothing are marked read-only
for the client, and a read-only tool offers no option that writes a file
(`--export`, `--output`): a client may run it without asking. Nor does a tool
offer an option that names where a credential is sent: a `host`, `gateway` or
`tunnel` to query, the `api` of `uqs_target_config_push`, or a `password_env`
beside a deployed target (`uqs_data_diff`, `uqs_target_tunnel_check`). The CLI
keeps all of those options.

Flow segmentation's four tools only read: `uqs_segment_list`, `uqs_segment_show`
(a window's segment statistics, at most 31 days), `uqs_segment_model_show` and
`uqs_segment_model_diff`. Their inputs, outputs and refusals are in
[flow-segmentation.md](flow-segmentation.md#reading-it-back).
