/ hdb_reader.q - READ-ONLY identity of one HDB reader process, as JSON.
/ .
/ Sent over IPC as one lambda by uqs.attach.backfill, to every process
/ discovery lists as an hdb, to decide which of them SERVE a given
/ destination (and so which are told to reload after a backfill into it).
/ Changes nothing: no set, no insert, no reload. A process that lacks a
/ variable answers a default, and the Python side decides what that means.
/ .
/ hdbdir is the directory the database was loaded from: loading a database
/ directory makes it the process's working directory, so `system"pwd -P"` is the
/ physical path its partitions are mapped from (plain `pwd` reports $PWD, a link the process was
/ started from). partitions is how many partition values
/ the process currently maps (.Q.PV), i.e. what it will show a query before a
/ reload.
/ .
/ serves is answered only when the request names `dir`, the directory the caller means: the
/ caller on another machine holds the pin as written, which can reach the database through a
/ link, while hdbdir is the physical path. This process resolves both on its own host, so the
/ comparison is one it can make (in a subshell: q's own `cd` would move this process): serves is false when the directory cannot be resolved here, and
/ null when no directory was asked about.
/ .
/ @param req JSON, optionally {"dir": the directory asked about}
/ @return JSON string
{[req]
 g:{@[value;x;y]};
 prm:g[`.proc.params;()!()];
 stack:$[`stackid in key prm;"," sv prm`stackid;""];
 pv:g[`.Q.PV;()];
 r:.j.k $[10h=type req;req;string req];
 here:first system"pwd -P";
 want:$[(99h=type r) and `dir in key r;r`dir;""];
 phys:{[d] $[(0=count d) or d like "*'*";"";first @[system;"(cd '",d,"' && pwd -P)";{enlist ""}]]};
 serves:$[count want;$[count w:phys want;w~here;0b];0b];
 .j.j `procname`proctype`stackid`hdbdir`partitions`lastpartition`port`host`serves!(
  string g[`.proc.procname;`];string g[`.proc.proctype;`];stack;here;
  count pv;$[count pv;string last pv;""];`long$system"p";string .z.h;$[count want;serves;(::)])}
