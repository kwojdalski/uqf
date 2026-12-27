/ uqs_first_day.q - an HDB process serves a database that does not hold every declared table yet.
/ .
/ On a stack's first day the HDB can be empty, or hold a sample whose missing tables could not be written into it (the filler needs
/ KDB-X's kx.os module, or PeachQ). TorQ's data-access API ends the process then ("Missing table from HDB in schema"): no query over both
/ tiers was answered that day, and the day saved at its end was served by nobody until someone started hdb1 by hand. So
/ the declared tables the database lacks are defined here, empty, with the partition column a stored one has. The reload that
/ follows the first save maps the stored ones over them.
/ .
/ An HDB that holds no day and once did is not a first day (uqs_mounted.q): its volume is not mounted, and the process ends, saying so.
/ .
/ Loaded by hdb1 and hdb2 after the database, whose directory is the working directory then (VENDORED_LOAD_OVERLAY in
/ python/uqs/src/uqs/stack/procs.py). Where the database holds them all, as on every later day, it does nothing.

/ The tables a schema file declares, one definition to a line.
/ @private
.qtorq.firstday.declared:{[f] n:{(x?":")#x} each l where (l:read0 f) like "*:(*"; distinct `$n where (0<count each n) and all each n in\: .Q.an}

/ Define the ones the process lacks.
/ @param f the schema file, a file symbol
/ @return their names
/ @private
.qtorq.firstday.define:{[f]
    had:tables[];
    if[0=count lacks:.qtorq.firstday.declared[f] except had; :lacks];
    system "l ",1_string f;
    {[t] t set `date xcols update date:`date$() from @[0!0#get t;cols t;`#]} each lacks;
    / the file defined the stored ones too: they are mapped again
    if[count had; system "l ."];
    / the gateway asks which dates are here: one before any, as nothing is
    if[0=count @[get;`.Q.PV;{[e] ()}]; .Q.pf:`date; .Q.PV:.Q.pv:enlist 2000.01.01];
    lacks}

/ TorQ's `reload; what the API knows of the tables is read again, as they were stand-ins.
/ @private
.qtorq.firstday.reload:{[f;x] r:f x; if[`getmetainfo in key `.checkinputs; `.dataaccess.metainfo upsert .checkinputs.getmetainfo[]]; r}

{[f]
    if[count why:@[{.qtorq.mounted.refusal . hsym `$getenv each x};`KDBHDB`KDBTPLOG`KDBWDB;{[e] .lg.w[`uqs_first_day;"could not tell whether the HDB is mounted: ",e]; ""}]; .lg.e[`uqs_first_day;"not started: ",why]; exit 1];
    @[.qtorq.mounted.no_longer_new;hsym `$getenv`KDBHDB;::];
    if[()~key f; :(::)];
    lacks:@[.qtorq.firstday.define;f;{[e] .lg.e[`uqs_first_day;"the declared tables could not be defined: ",e]; `symbol$()}];
    if[count lacks;
        .lg.w[`uqs_first_day;(string count lacks)," declared table(s) are not in the HDB yet and are served empty: ",", " sv string 5 sublist lacks];
        `reload set .qtorq.firstday.reload[reload]]} hsym `$getenv[`TORQDATA],"/database.q";
