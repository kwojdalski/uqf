/ probe.q - READ-ONLY state of one TorQ process, as JSON.
/ .
/ Sent over IPC as one lambda by uqs.attach.remote. It changes nothing on the
/ process (no set, no insert, no subscribe). Every variable it reads goes
/ through g, a guarded lookup, so a process that lacks one (another proctype,
/ another TorQ) answers with a default and the Python side decides whether the
/ default is acceptable. Lambdas have no closures: helpers take g explicitly.
/ .
/ Discovery also resolves `resolve`, a host name, with .Q.addr (#1651): the name a
/ publisher on another machine registers under, which discovery must reach back to.
/ resolved is its IPv4 address, or "" when the name does not resolve there (.Q.addr
/ answers -1i, 255.255.255.255, for such a name under KDB-X).
/ .
/ @param req JSON {"tables": ["name", ...], "resolve": "host"} - the tables the caller
/   cares about, and for discovery, a host name to resolve
/ @return JSON string
{[req]
 r:.j.k $[10h=type req;req;string req];
 want:`$(),r`tables;
 g:{@[value;x;y]};
 pt:.proc.proctype;
 cnt:{[t] $[t in tables[];count value t;-1]};
 sch:{[t] $[t in tables[];flip (string exec c from meta t;string exec t from meta t);()]};
 prm:{[k] $[k in key .proc.params;"," sv .proc.params k;""]};
 own:g[`.uqfattach.owned;()!()];
 own:$[count own;(key own)!.j.k each value own;()!()];
 base:`procname`proctype`stackid`torq`kdb`port`host`schemafile`tplogdir`procfile`owned!(
  string .proc.procname;string pt;prm`stackid;.proc.getversion[];string .z.K;`long$system"p";string .z.h;
  prm`schemafile;prm`tplogdir;prm`procfile;own);
 base[`names]:string each distinct (key `.),.Q.res,key .q;
 / The TorQ sort rules the process holds, and where it reads them from (#1517): the
 / wdb, sort and sortworker settings name .wdb.sortcsv, the rdb .rdb.sortcsv, and
 / .sort.sorttab falls back to .sort.defaultfile. A relative path is the process's cwd's.
 / An rdb sorts too: its end-of-day savetable runs .sort.sorttab on every table it saves
 / (.rdb.savetables, reported below), so its rows count as much as a wdb's (#3373).
 sp:g[`.sort.params;([]tabname:`$();att:`$();column:`$();sort:`boolean$())];
 base[`sortrows]:select tabname:string tabname,att:string att,col:string column,sort from sp;
 base[`sortcsv]:string g[`.wdb.sortcsv;g[`.rdb.sortcsv;g[`.sort.defaultfile;`]]];
 base[`cwd]:system"cd";
 base[`sortreload]:@[{`getsortcsv in key x};`.sort;0b];
 base[`sorttypes]:string each (),g[`.wdb.sorttypes;`$()];
 base[`sortworkertypes]:string each (),g[`.wdb.sortworkertypes;`$()];
 ext:()!();
 if[pt in `segmentedtickerplant`segmentedchainedtickerplant;
  subs:g[`.stpps.subrequestall;()!()];
  filt:g[`.stpps.subrequestfiltered;([]tbl:`$())];
  logs:g[`currlog;([tbl:`$()]logname:`$();handle:`int$())];
  mt:g[`.stpm.metatable;([]logname:`$();tbls:())];
  mc:g[`.stplg.msgcount;()!()];
  rc:g[`.stplg.rowcount;()!()];
  ut:g[`.stplg.updtab;()!()];
  inl:{[l;t] t in l};
  logfiles:{[l;m;t] names:distinct (exec logname from l where tbl=t),exec logname from m where t in/: tbls;
   {[l;n] `name`size`open!(string n;@[hcount;n;-1];not null first exec handle from l where logname=n)}[l]each names};
  ext:`chained`multilog`batchmode`createlogs`errmode`replayperiod`kdbtplog`dldir`custom`tables`published`schemas`subscribers`filtered`logs`msgcount`rowcount`buffered`updtab`logged`logfiles`replay!(
   g[`.sctp.chainedtp;0b];string g[`.stplg.multilog;`];string g[`.stplg.batchmode;`];g[`..createlogs;0b];g[`.stplg.errmode;0b];string g[`.stplg.replayperiod;`];
   string g[`.stplg.kdbtplog;`];string g[`.stplg.dldir;`];string each key g[`.stplg.custommode;()!()];
   string each tables[];string each g[`.stpps.t;`$()];
   want!sch each want;
   want!{[s;t] $[t in key s;count s t;0]}[subs]each want;
   want!{[f;t] count select from f where tbl=t}[filt]each want;
   want!{[l;t] $[t in exec tbl from l;string exec logname from l where tbl=t;()]}[logs]each want;
   want!{[m;t] $[t in key m;m t;0]}[mc]each want;
   want!{[m;t] $[t in key m;m t;0]}[rc]each want;
   want!cnt each want;
   want!{[u;t] t in key u}[ut]each want;
   want!{[a;b;c;t] all t in/: (a;b;c)}[g[`.stplg.t;`$()];g[`.stplg.logtabs;`$()];g[`.stplg.rolltabs;`$()]]each want;
   want!logfiles[logs;mt]each want;
   want!{[t] count @[.stplg.replaylog;enlist t;()]}each want)];
 if[pt~`rdb;
  subs:g[`.sub.SUBSCRIPTIONS;([]table:`$();active:`boolean$())];
  ext:`subscribeto`subscribesyms`subfiltered`ignorelist`subtables`tables`schemas`rows`hdbdir`reloadenabled`tickerplanttypes`subscribed`savetables!(
   string each (),g[`.rdb.subscribeto;`];string each (),g[`.rdb.subscribesyms;`];g[`.rdb.subfiltered;0b];string each (),g[`.rdb.ignorelist;`$()];string each (),g[`.rdb.subtables;`$()];
   string each tables[];want!sch each want;want!cnt each want;
   string g[`.rdb.hdbdir;`];g[`.rdb.reloadenabled;0b];string each (),g[`.rdb.tickerplanttypes;`$()];
   string exec table from subs where active;g[`.rdb.savetables;1b])];
 if[pt~`wdb;
  subs:g[`.sub.SUBSCRIPTIONS;([]table:`$();active:`boolean$())];
  ext:`subtabs`subsyms`ignorelist`mode`writedownmode`savedir`hdbdir`tables`schemas`rows`tickerplanttypes`subscribed`sortrows`tablelist!(
   string each (),g[`.wdb.subtabs;`];string each (),g[`.wdb.subsyms;`];string each (),g[`.wdb.ignorelist;`$()];string g[`.wdb.mode;`];string g[`.wdb.writedownmode;`];
   string g[`.wdb.savedir;`];string g[`.wdb.hdbdir;`];string each tables[];want!sch each want;want!cnt each want;
   string each (),g[`.wdb.tickerplanttypes;`$()];string exec table from subs where active;
   select tabname:string tabname,att:string att,col:string column,sort from sp;
   string each @[.wdb.tablelist;::;`$()])];
 if[pt~`discovery;
  rs:$[`resolve in key r;`$r`resolve;`];
  ad:$[null rs;0i;@[.Q.addr;rs;0i]];
  ext:`services`resolved!(select procname:string procname,proctype:string proctype,hpup:string hpup from .servers.SERVERS;
   $[(null ad) or ad in 0 -1i;"";"." sv string "i"$0x0 vs ad])];
 .j.j base,ext}
