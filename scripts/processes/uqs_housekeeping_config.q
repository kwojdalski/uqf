/ uqs_housekeeping_config.q - point TorQ's housekeeping at the rules uqs generates,
/ and define the one rule function they add.
/ .
/ Loaded by housekeeping1 BEFORE ${KDBCODE}/processes/housekeeping.q
/ (VENDORED_LOAD_OVERLAY in python/uqs/src/uqs/stack/procs.py). housekeeping.q
/ reads its rules' path once, as `inputcsv:@[value;`.hk.inputcsv;...]`, when it
/ loads. TorQ's settings/housekeeping.q has set .hk.inputcsv by then, to the
/ site's appconfig/housekeeping.csv, which tars tickerplant logs; a value set
/ here is the one it keeps, and the site's file is not read (#2155).
/ .
/ The generated file is written into TORQDATA by bootstrap
/ (python/uqs/src/uqs/stack/housekeeping.py), which declares the replay
/ retention window its tickerplant-log rule is aged by, and the schedule
/ read here into .hk.runtimes - which housekeeping.q, too, reads once as it
/ loads, to set its timers (#2150).

.hk.inputcsv:hsym `$getenv[`TORQDATA],"/housekeeping.csv";
.hk.runtimes:exec runtime from (enlist "T";enlist ",") 0: hsym `$getenv[`TORQDATA],"/housekeeping_schedule.csv";

/ The HDB reload (.qtorq.reload_hdb) finds the HDBs among the servers TorQ
/ knows, and TorQ registers only the process types a process names here;
/ housekeeping names none. It connects when it reloads (.qtorq.hk.connect) -
/ hdbcompress's run and `uqs data compress`'s reload (.qtorq.hk.reload) -
/ not at startup: no handle held to an HDB all day for a rule that runs once.
/ The gateways too, to tell them `reloadend` after the reload (.qtorq.reload_hdb).
/ `hdb`gateway are .qtorq.hdb_type and .qtorq.gateway_type, written out: torq_pipeline.q
/ defines them after this loads.
.servers.CONNECTIONS:distinct @[value;`.servers.CONNECTIONS;`symbol$()],`hdb`gateway;

/ Register and open the HDBs named above. TorQ makes no connection at startup
/ unless asked (.servers.STARTUP), so each reload asks first; one it cannot
/ reach is the reload's to report, as it does.
/ @return ::
.qtorq.hk.connect:{[]
  @[.servers.startup;::;{[e] .lg.w[`housekeeping;"could not register the HDBs to reload: ",e]}];
  };

/ Ask every HDB to reload, connecting first: what `uqs data compress` sends
/ once, after the last partition it compressed (stack/compress.py, #2147).
/ Held, as every reload uqf sends (.qtorq.reload_hdb_held): never while a
/ writer's claim on the root is live.
/ @param hdb the HDB root, a file symbol
/ @return `registered`opened`reloaded - .qtorq.reload_hdb's counts
/ @throws the lock's error when the root is still held after the wait
.qtorq.hk.reload:{[hdb] .qtorq.hk.connect[]; .qtorq.reload_hdb_held hdb};

/ Whether TorQ's replay reads a gzipped log on this host: tickerlogreplay.q's
/ replayinner refuses one off Linux and before kdb+ 4.0.
/ @return boolean
.qtorq.hk.gzreplayable:{[] (.z.o like "l*") and .z.K>=4};

/ gzip one file into <file>.gz, replacing a copy already there.
/ @param keep boolean   keep the original beside the gzipped copy
/ @param file string    the file's path
/ @return boolean       false when gzip failed, which is logged
.qtorq.hk.gzip:{[keep;file]
  cmd:"gzip -f",$[keep;"k";""]," \"",file,"\"";
  @[{[c] .proc.sys c; 1b};cmd;{[f;e] .lg.e[`housekeeping;"Failed to zip ",f," : ",e]; 0b}[file]]};

/ Which files of a directory running processes hold open. A process keeps writing to a file that was gzipped and unlinked under
/ it, so what it says from then on is lost.
/ .
/ One look for the whole directory: a look costs a tenth of a second, which one per log made 16 minutes for 10,000 of them.
/ Files are matched by inode, as lsof escapes a name it cannot print. Linux: /proc's descriptors, which needs nothing
/ installed; else lsof. The shell that asks holds `file` open too, and must be in the answer: that proves the look works at
/ all (no lsof, a find without -printf, a /proc that hides descriptors). $PPID of its child is its own pid. A process of
/ another user is not seen - the logs here are this user's own processes'.
/ @param dir string    the directory
/ @param file string   the name of a file in it
/ @return dict         name (a symbol) to the pids holding it, for the files held
/ @throws "cannot tell who holds ..." when the look does not see its own handle
.qtorq.hk.look:raze(
  "if [ -d /proc/self/fd ]; then { find . -maxdepth 1 -type f -printf 'F %i.%D %f\\n'; find -L /proc/[0-9]*/fd -maxdepth 1 -type f -printf 'H %i.%D %p\\n'; }";
  " | awk '$1==\"F\"{k=$2; sub(/^F [^ ]* /,\"\"); n[k]=$0; next} $2 in n{split($3,a,\"/\"); print a[3]\" \"n[$2]}';";
  " else { find . -maxdepth 1 -type f -exec stat -f 'F %i %N' {} +; PATH=$PATH:/usr/sbin lsof -F pi +d \"$(pwd -P)\"; }";
  " | awk '/^F /{k=$2; sub(/^F [^ ]* \\.\\//,\"\"); n[k]=$0; next} /^p/{p=substr($0,2); next} /^i/{k=substr($0,2); if(k in n) print p\" \"n[k]}'; fi");
.qtorq.hk.held_in:{[dir;file]
  q1:{"'",ssr[x;"'";"'\\''"],"'"};
  out:@[system;"(cd ",q1[dir]," && exec 9<",q1[file]," && sh -c 'echo $PPID' 9<&- && (",.qtorq.hk.look,") 9<&- 2>/dev/null; true)";{[e] ()}];
  own:first out; at:(1_out)?\:" "; pids:at#'1_out; names:`$(1+at)_'1_out;
  if[$[0=count own; 1b; not any (pids~\:own) and names=`$file]; '"cannot tell who holds the files of ",dir," open"];
  i:where not pids~\:own;
  distinct each ("J"$pids i) group names i};

/ The last look, for the files after the first: a minute old at most. A log quiet for ten days that a process opens within it
/ would be missed.
.qtorq.hk.last_look:`dir`at`held!("";0Np;(`symbol$())!());

/ Which processes hold a file open, by one look at its directory for all of them.
/ @param file string   the file's path
/ @return long list    the pids, empty when none
/ @throws as .qtorq.hk.held_in
.qtorq.hk.holders:{[file]
  i:last where file="/"; dir:$[null i; "."; 0=i; "/"; i#file]; name:$[null i; file; (1+i)_file];
  look:.qtorq.hk.last_look;
  if[not (dir~look`dir) and .z.p<look[`at]+0D00:01; .qtorq.hk.last_look:look:`dir`at`held!(dir;.z.p;.qtorq.hk.held_in[dir;name])];
  $[(`$name) in key look`held; look[`held]`$name; `long$()]};

/ The rule function for a process log: gzip it in place, unless a process still holds it open: a quiet one (a connector with
/ nothing to say for ten days) went on writing to the unlinked file. It is looked at again on the next run. TorQ's own `zip` runs
/ /bin/gzip, which macOS does not have, so no log was zipped there and the gzipped
/ ones the next rule removes never existed (#3508); this runs the gzip on the PATH.
/ @param file string   the file, as housekeeping's find returns it
/ @return ::
logzip:{[file]
  held:@[.qtorq.hk.holders;file;{[e] e}];
  if[10h=type held; .lg.w[`housekeeping;"left ",file," as it is: ",held]; :(::)];
  if[count held; .lg.o[`housekeeping;"left ",file," as it is: process ",(", " sv string held)," holds it open"]; :(::)];
  .lg.o[`housekeeping;"zipping ",file];
  .qtorq.hk.gzip[0b;file];
  };

/ The rule function for a segmented tickerplant's log directory for one day:
/ gzip it so that TorQ's replay reads it at every step. Never a tarball, which
/ replay cannot read at all.
/ .
/ Replay (tickerlogreplay.q's getstplogs) takes a gzipped `stpmeta` to mean
/ that every log beside it is gzipped, and otherwise reads the logs as they
/ were written. So each log is first copied gzipped beside its original, then
/ `stpmeta` is gzipped, and only then are the originals removed. A failure
/ before `stpmeta` leaves the directory as the plant wrote it, plus copies
/ replay does not read and a later run replaces; a failure after it leaves
/ originals replay no longer reads and a later run removes.
/ .
/ Where TorQ cannot replay a gzipped log at all, the directory is left as it is.
/ A streaming job's catch-up does not read a zipped day: .qtorq.day_logs refuses it
/ by name, and the job is marked not caught up (OPSSCR-6).
/ @param dir string   the directory, as housekeeping's find returns it
/ @return ::
tplogzip:{[dir]
  if[not .qtorq.hk.gzreplayable[];
    .lg.w[`housekeeping;"left ",dir," as written: TorQ replays a gzipped log only on Linux, with kdb+ 4.0 or later"];
    :(::)];
  names:string key hsym `$dir;
  plain:names where not names like "*.gz";
  logs:plain where not plain like "stpmeta";
  .lg.o[`housekeeping;"zipping tickerplant log directory ",dir];
  if[not all .qtorq.hk.gzip[1b] each (dir,"/"),/:logs; :(::)];
  if[any plain like "stpmeta"; if[not .qtorq.hk.gzip[0b;dir,"/stpmeta"]; :(::)]];
  {[f] @[hdel;hsym `$f;{[f;e] .lg.e[`housekeeping;"Failed to remove ",f," : ",e]}[f]]} each (dir,"/"),/:logs;
  };

/ Compress one HDB to the policy .cmp.inputcsv names, with .qtorq.compress.run_held
/ (torq_compress_survey.q): the selection and the hold `uqs data compress` makes, so a
/ partition the coverage ledger says is still being written is left alone (#2176).
/ @param dir string   the HDB root
/ @return table       .qtorq.compress.run_held's, a row per file changed
/ @throws what .qtorq.compress.run_held throws, and .cmp.inputcsv's undefined-name error where
/   TorQ's compress.q is not loaded
.qtorq.hk.compress:{[dir]
  conf:.cmp.inputcsv;
  conf:$[10h=type conf;conf;string conf];
  .qtorq.hk.connect[];
  .lg.o[`housekeeping;"compressing ",dir," to the compression policy ",conf];
  .qtorq.compress.run_held[hsym `$dir;conf]};

/ The rule function for the HDB (#2150): bring it to the declared compression
/ policy with TorQ's .cmp, through .qtorq.compress.run_held - partition by
/ partition under the HDB write lock, holding back what is still being written,
/ the checked apply, then the HDB reload when a file changed. Never housekeeping.q's
/ kdbzip, which compresses every file with one hard-coded algorithm. The
/ policy ages each table's partitions (its minage), so young ones are left
/ alone; every partition older than that is considered.
/ .
/ A failed run - .cmp refusing the config, or a file not brought to its target
/ state - is logged as an error, as housekeeping.q's rm and zip log theirs, and
/ returned as an empty list: housekeeping runs its rules one after another,
/ and a rule that raised would stop the rest of the run.
/ @param dir string   the HDB root, as housekeeping's find returns it
/ @return table       .qtorq.compress.run_held's, a row per file changed; () after a failure
hdbcompress:{[dir]
  r:@[.qtorq.hk.compress;dir;{[dir;e] .lg.e[`housekeeping;"Failed to compress ",dir," : ",e]; ()}[dir]];
  if[98h=type r; .lg.o[`housekeeping;"compressed ",string[count r]," file(s) under ",dir]];
  r};
