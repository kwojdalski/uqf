/ compress_offline_main.q - run compress_offline.q's engine: `uqs data compress --offline`.
/ .
/ Run as:  q scripts/hdb/compress_offline_main.q <mode> <hdb root> <tables, comma-separated>
/            <first partition|none> <last partition|none> <algorithm name> <algorithm number>
/            <block size> <level> <scratch dir> <stop file|none> <stop time|none> <reserve bytes>
/            <fsync python|none>
/ from the repository root. <mode> is plan (reads only: prints PLAN|json) or apply (prints
/ COLUMN|json for each column, then RESULT|json). A first and last partition are inclusive
/ dates YYYY.MM.DD; the stop time is a UTC timestamp, q's literal form. A refusal goes to
/ stderr with exit 1. `none` is spelt out because q reads a word starting with `-` as an option.
/ The caller (python/uqs/src/uqs/stack/hdb_compress_offline.py) holds nothing: the claims
/ on each table/partition are taken here, in this process (.qetl.io.claimed).

/ Loaded unless a test has loaded it already and replaced a hook (.qcmpo.hook).
if[not `plan in key `.qcmpo; system "l scripts/hdb/compress_offline.q"];

args:.z.x;
if[14>count args; .qcmpo.refuse "needs 14 arguments - see the header"];
opt:{[a] $["none"~a; ""; a]};
num:{[a;what] $[null n:"J"$a; .qcmpo.refuse what," is not a whole number: ",a; n]};
day:{[a;what] $["none"~a; 0Nd; null d:"D"$a; .qcmpo.refuse what," is not YYYY.MM.DD: ",a; d]};
c:`root`tables`first`last`algname`alg`blk`lvl`scratch`stopfile`stopat`reserve!(
    .qcmpo.hp args 1;`$"," vs args 2;day[args 3;"the first partition"];day[args 4;"the last partition"];
    args 5;num[args 6;"the algorithm"];num[args 7;"the block size"];num[args 8;"the level"];
    args 9;opt args 10;$["none"~args 11; 0Np; "P"$args 11];num[args 12;"the reserve"]);
if[(not "none"~args 11) and null c`stopat; .qcmpo.refuse "the stop time is not a timestamp: ",args 11];
.qcmpo.fsyncpy:args 13;
.qetl.job.bounded.state.op:"uqs data compress --offline";
mode:`$args 0;
if[not mode in `plan`apply; .qcmpo.refuse "the mode is plan or apply"];
out:.[{[m;c] $[m=`plan; .qcmpo.report c; .qcmpo.apply c]};(mode;c);{[e] .qcmpo.refuse e}];
.qcmpo.say[$[mode=`plan;"PLAN";"RESULT"];out];
exit 0
