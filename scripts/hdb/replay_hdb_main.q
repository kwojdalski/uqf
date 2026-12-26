/ replay_hdb_main.q - run replay_hdb.q's engine: `uqs data replay --into-tickerplant`.
/ .
/ Run as:  q scripts/hdb/replay_hdb_main.q <mode> <hdb root> <tables, comma-separated>
/            <first partition|none> <last partition|none> <from|none> <to|none> <speed> <offset s>
/            <host> <port> <max rows> <stop file|none> <stop time|none> <progress s>
/            <user|none> <password variable|none>
/ from the repository root. <mode> is plan (reads the HDB and checks the target: prints PLAN|json)
/ or apply (prints PROGRESS|json every so often, then RESULT|json). A partition is a date
/ YYYY.MM.DD; from, to and the stop time are UTC timestamps, q's literal form. A refusal goes to
/ stderr with exit 1. `none` is spelt out because q reads a word starting with `-` as an option.
/ The password is read from the environment variable named, never from the command line.
/ The caller (python/uqs/src/uqs/stack/replay_hdb.py) refuses a target that is the HDB's own stack.

if[not `report in key `.qrph; system "l scripts/hdb/replay_hdb.q"];

args:.z.x;
if[17<>count args; .qrph.refuse "needs 17 arguments - see the header"];
opt:{[a] $["none"~a; ""; a]};
num:{[a;what] $[null n:"J"$a; .qrph.refuse what," is not a whole number: ",a; n]};
flt:{[a;what] $[null n:"F"$a; .qrph.refuse what," is not a number: ",a; n]};
day:{[a;what] $["none"~a; 0Nd; null d:"D"$a; .qrph.refuse what," is not YYYY.MM.DD: ",a; d]};
ts:{[a;what;none] $["none"~a; none; null d:"P"$a; .qrph.refuse what," is not a timestamp: ",a; d]};
mode:`$args 0;
if[not mode in `plan`apply; .qrph.refuse "the mode is plan or apply"];
speed:flt[args 7;"the speed"];
if[speed<0; .qrph.refuse "the speed cannot be negative"];
rows:num[args 11;"the batch size"];
if[rows<1; .qrph.refuse "the batch size must be at least 1: a batch of none never advances (#3542)"];
lo:ts[args 5;"the start";0Np];
if[null lo; .qrph.refuse "the start of the range is needed"];
c:`tabs`first`last`lo`hi`thr`speed`maxrows`stopfile`stopat`every!(
    `$"," vs args 2;day[args 3;"the first partition"];day[args 4;"the last partition"];lo;
    ts[args 6;"the end";0Wp];lo+(`long$1e9*flt[args 8;"the start offset"]);speed;rows;
    opt args 12;ts[args 13;"the stop time";0Np];flt[args 14;"the progress interval"]);
.qrph.open args 1;
bad:c[`tabs] except tables[];
if[count bad; .qrph.refuse "the HDB has no table ",(", " sv string bad)," in its newest partition, which q reads the tables from - if an older one holds it, `uqs data check --apply` adds it there, empty"];
nots:c[`tabs] where not `time in/: cols each c`tabs;
if[count nots; .qrph.refuse "no `time` column in ",", " sv string nots];
user:opt args 15;
secret:$[count user; $[count p:opt args 16; getenv `$p; ""]; ""];
h:.qrph.connect[args 9;num[args 10;"the port"];user;secret];
findings:$[null h; enlist "the tickerplant at ",args[9],":",args[10]," cannot be reached"; .qrph.preflight[h;c`tabs]];
if[mode=`apply;
    if[count findings; .qrph.refuse "; " sv findings];
    c[`h]:h;
    c[`order]:.qrph.order[h;c`tabs];
    out:.qrph.apply c;
    .qrph.say["RESULT";out];
    exit 0];
out:.qrph.report c;
out[`target]:`reachable`findings!(not null h;findings);
.qrph.say["PLAN";out];
exit 0
