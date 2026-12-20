/ disk_marks.q - READ-ONLY: what ONE table left on THIS process's disk, for a
/ stack on another machine (#1651). Asked of the tickerplant, whose machine
/ holds the stack's storage, by detach's publication evidence (evidence.py),
/ which reads the same places itself when the stack is on its own machine:
/   * earlier days' logs: <logdir>/<day>/<plant>_<table><14 characters>, or
/     the same gzipped (`.gz`), as housekeeping leaves them, sized by what the
/     gzip trailer says the plant wrote (#2913), or - when that says empty, as
/     it does for a multi-member file or a 4 GiB log - by the stream (as
/     evidence._log_size);
/   * a partition of the table under each of `dirs` (the wdb's save directory,
/     the HDB): <dir>/<partition>/<table>, and the same under each segment the
/     dir's par.txt names, where TorQ's wdb moves a partition (.Q.par, #2913).
/ A dir is listed with its segments as (enlist root),segs: root,segs would
/ splice root's characters in, each then a "root" of its own (#3018).
/ What cannot be read, or is not there, is named in `unread`: a directory the
/ attachment recorded that does not exist (an unmounted volume) or cannot be
/ listed, a partition that cannot be looked into, a log that cannot be sized.
/ Evidence counts each as publication, because absence is unproven (#3177).
/ It changes nothing on the process.
/ .
/ A dir flagged in `lazy` may be missing: the wdb makes its save directory on
/ its first save (TorQ's wdb.q checks `key savedir` before using it).
/ @param req JSON {"logdir", "plant", "table", "dirs": ["path", ...],
/   "lazy": [true|false per dir]}
/ @return JSON {"logs": [{"name", "size"}], "partitions": [true|false per dir],
/   "unread": ["what could not be read", ...]}
{[req]
 r:.j.k $[10h=type req;req;string req];
 t:r`table;
 look:{[d] k:@[key;hsym`$d;`unreadable];
  $[`unreadable~k;`unreadable;0h=type k;`missing;11h=type k;k except `;`file]};
 said:{[what;d;k] what," ",d,$[`missing~k;" does not exist";`file~k;" is not a directory";" cannot be read"]};
 pat:r[`plant],"_",t,14#"?";
 top:$[count r`logdir;look r`logdir;`symbol$()];
 days:$[11h=type top;string top;()];
 dirs:(r[`logdir],"/"),/:days;
 ks:look each dirs;
 listed:11h=type each ks;
 files:raze {[p;dir;k] f:string k;(dir,"/"),/:f where (f like p) or f like p,".gz"}[pat]'[dirs where listed;ks where listed];
 written:{[f] h:hsym`$f;c:hcount h;
  $[not f like "*.gz";c;c<4;'"truncated";8<n:0x0 sv 0x00000000,reverse read1(h;c-4;4);n;
   "J"$first system "gzip -dc '",f,"' | head -c 9 | wc -c"]};
 sizes:{[written;f] @[written;f;-1]}[written] each files;
 ok:sizes>=0;
 logs:{[f;n] `name`size!(last "/" vs f;n)}'[files where ok;sizes where ok];
 segs:{[root] f:hsym`$root,"/par.txt";
  if[()~key f;:enlist root];
  named:trim read0 f;
  named:named where 0<count each named;
  (enlist root),{[root;s] $["/"=first s;s;root,"/",s]}[root] each named};
 roots:{[segs;d] $[d~"";enlist d;@[segs;d;`unreadable]]}[segs] each (),r`dirs;
 seek:{[look;said;t;s] k:look s;
  if[-11h=type k;:(0b;enlist said["the directory";s;k])];
  m:{[t;s;p] @[key;hsym`$s,"/",p,"/",t;`unreadable]}[t;s] each string k;
  bad:`unreadable~/:m;
  (any not (()~/:m) or bad;("the partition ",/:(s,"/"),/:(string k) where bad),\:" cannot be read")}[look;said;t];
 bad:-11h=type each roots;
 lazy:$[`lazy in key r;`boolean$(),r`lazy;count[(),r`dirs]#0b];
 marks:{[seek;look;d;bad;lz;rs] $[(d~"") or bad;(0b;());lz and `missing~look d;(0b;());[s:seek each rs;(any s[;0];raze s[;1])]]}[seek;look]'[(),r`dirs;bad;lazy;roots];
 unread:($[(-11h=type top) and count r`logdir;enlist said["the log directory";r`logdir;top];()]),
  (said["the log directory";;`unreadable] each (dirs where `unreadable~/:ks)),
  ("the earlier log ",/:(files where not ok),\:" cannot be read"),
  ("the par.txt in ",/:((),r`dirs) where bad),\:" cannot be read";
 unread,:raze {x 1} each marks;
 .j.j `logs`partitions`unread!(logs;`boolean${x 0} each marks;unread)}
