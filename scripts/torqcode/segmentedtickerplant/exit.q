/ exit.q - a tickerplant that fails while it loads says why, once.
/ .
/ TorQ's stplog.q answers a non-zero exit with .lg.e "Bad exit!", and while a process loads .lg.e itself exits: on KDB-X, whose
/ exit runs .z.exit again, the two called each other until 'stack, 661 lines under the one that said what was wrong, and
/ `uqs start` prints the last ten. So any failure of a load (an older release's log, a schema that does not load, a log
/ directory that cannot be written) showed no reason.
/ .
/ torq.q loads KDBSERVCODE/<proctype>/ straight after KDBCODE/<proctype>/, so this runs before anything else can fail there, on
/ stp1 and, by its -parentproctype, on sctp1. A clean exit's flush and a bad exit after the start are TorQ's own, unchanged.

/ Run TorQ's exit handler f, but for a failure of the load: what failed has logged it.
/ @param f the handler this wraps
/ @param code the exit code
.uqf.stp_exit:{[f;code] if[(code~0i) or .proc.initialised; :f code]; .lg.o[`stpexit;"exited with code ",string[code]," before the process had started"];}

.dotz.set[`.z.exit;.uqf.stp_exit[@[value;.dotz.getcommand`.z.exit;{{[x]}}]]];
