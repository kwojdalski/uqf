/ compress_offline_main.q - run compress_offline.q's engine: `uqs data compress --offline`.
/ .
/ Run as:  q scripts/hdb/compress_offline_main.q <mode> <hdb root> <tables, comma-separated>
/            <first partition|none> <last partition|none> <older than, days>
/            <algorithm number|none> <block size|none> <level|none> <compression policy csv>
/            <scratch dir> <stop file|none> <stop time|none> <reserve bytes> <fsync python|none>
/ from the repository root. <mode> is plan (reads only: prints PLAN|json) or apply (prints
/ COLUMN|json for each column, then RESULT|json). A first and last partition are inclusive
/ dates YYYY.MM.DD; the stop time is a UTC timestamp, q's literal form. An algorithm, block
/ size or level of `none` is each column's policy's (compress_offline.q, THE POLICY). A
/ refusal goes to stderr with exit 1. `none` is spelt out because q reads a word starting
/ with `-` as an option.
/ The caller (python/uqs/src/uqs/stack/hdb_compress_offline.py) holds nothing: the claims
/ on each table/partition are taken here, in this process (.qetl.io.claimed).

/ Loaded unless a test has loaded it already and replaced a hook (.qcmpo.hook).
if[not `plan in key `.qcmpo; system "l scripts/hdb/compress_offline.q"];

args:.z.x;
if[15>count args; .qcmpo.refuse "needs 15 arguments - see the header"];
opt:{[a] $["none"~a; ""; a]};
num:{[a;what] $[null n:"J"$a; .qcmpo.refuse what," is not a whole number: ",a; n]};
given:{[a;what] $["none"~a; 0N; num[a;what]]};
day:{[a;what] $["none"~a; 0Nd; null d:"D"$a; .qcmpo.refuse what," is not YYYY.MM.DD: ",a; d]};
c:`root`tables`first`last`older`ovalg`ovblk`ovlvl`scratch`stopfile`stopat`reserve!(
    .qcmpo.hp args 1;`$"," vs args 2;day[args 3;"the first partition"];day[args 4;"the last partition"];
    num[args 5;"the least age"];given[args 6;"the algorithm"];given[args 7;"the block size"];given[args 8;"the level"];
    args 10;opt args 11;$["none"~args 12; 0Np; "P"$args 12];num[args 13;"the reserve"]);
if[(not "none"~args 12) and null c`stopat; .qcmpo.refuse "the stop time is not a timestamp: ",args 12];
/ the policy as managed compression scopes it: these tables, and the least age on top of
/ each row's minimum - or in its place, when the run names its days
c[`policy]:.qtorq.compress.scope[.qcmpo.read_policy args 9;c`tables;c`older;(not null c`first) or not null c`last];
.qcmpo.fsyncpy:args 14;
.qetl.job.bounded.state.op:"uqs data compress --offline";
mode:`$args 0;
if[not mode in `plan`apply; .qcmpo.refuse "the mode is plan or apply"];
out:.[{[m;c] $[m=`plan; .qcmpo.report c; .qcmpo.apply c]};(mode;c);{[e] .qcmpo.refuse e}];
.qcmpo.say[$[mode=`plan;"PLAN";"RESULT"];out];
exit 0
