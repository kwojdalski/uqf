/ asof.q - the as-of lookup: for each event row, the prevailing reference row.
/ .
/ ONE RULE, SHARED. A streaming job that marks a fill to a mid, and a
/ markout that reads the quote at trade_time+horizon, both ask the same
/ question: "what was the latest reference row for this key at or before
/ this instant, and how old is it?". Each used to answer it by hand, with
/ its own sortedness, its own idea of "too old" and its own "no quote yet"
/ (#1223). This is the answer once, as a PURE function: no state, no I/O, so
/ a live job and the backfill that re-derives its rows run the same code.
/ The stateful buffer a live job keeps its reference rows in is .qetl.enrich.
/ .
/ A reference row with a null ref_time prevails at no instant and is ignored.
/ .
/ NO LOOK-AHEAD. A reference row stamped after the event is never attached,
/ whatever its arrival order. The comparison is ref_time <= event_time, so a
/ reference row stamped EXACTLY at the event does count (aj's rule).

\d .

/ The oldest a reference row may be and still set a reference price: one
/ policy for every job that prices against the market - crypto_markout's
/ markouts and posbook's crypto marks (#886) - and for the .qf markout and
/ cross-reference primitives (markout_at_horizons, cross_ref_price_at and the
/ cross markouts, #3145), which read it when called. Five seconds, superbook's
/ expiry window for FX. Defined here, beside the as-of rule, because pricing
/ and execution read it and must not depend on microstructure.
.qf.mkt.reference_max_age:0D00:00:05

/ Private: refuse a max_age that is not a non-negative timespan atom (0Nn or
/ 0Wn for no limit).
/ @param who the caller's name, for the refusal
/ @param max_age the oldest a reference may be
/ @throws error naming who when max_age is not a timespan atom, or is negative
/ @private
.qf.mkt.require_max_age:{[who;max_age]
    if[not -16h=type max_age; '(string who),": max_age must be a timespan, e.g. 0D00:00:05 (0Wn for no limit), got type ",string type max_age];
    if[(not null max_age) and max_age<0D; '(string who),": max_age must not be negative"];
    }

/ Private: is a reference read at ref_time young enough to price an instant
/ at event_time? Null ref_time (no reference) is not; a null max_age is no
/ limit.
/ @param ref_time when each reference row was stamped
/ @param event_time the instant each is read at
/ @param max_age the oldest a reference may be
/ @return a boolean per row
/ @private
.qf.mkt.fresh:{[ref_time;event_time;max_age]
    (not null ref_time) and $[null max_age; 1b; (event_time-ref_time)<=max_age]}

/ The two columns a lookup adds after the attached ones.
.qf.mkt.result_cols:`staleness`status

/ Private: the names a spec must carry.
/ @private
.qf.mkt.spec_keys:`keys`ref_time`event_time`attach`tolerance

/ Private: is a table already sorted ascending by the columns, lexicographically, as xasc would leave it?
/ @private
.qf.mkt.in_order:{[t;cs]
    if[2>count t; :1b];
    tied:(count t)#1b;
    tied:-1_tied;
    bad:0b;
    i:0;
    while[i<count cs;
        c:t cs i;
        bad:bad | any tied & (-1_c)>1_c;
        tied:tied & (-1_c)=1_c;
        i+:1];
    not bad}

/ Attach the prevailing reference row to each event.
/ .
/ Result: the events, in their own order and with every column they came
/ with, then the attached columns (renamed as the spec says), then
/ `staleness` (event_time - ref_time, a timespan, null when nothing
/ prevails) and `status`:
/   `ok      a reference row prevails and is no older than the tolerance;
/            exactly AT the tolerance is still ok (age <= tolerance)
/   `stale   one prevails but is older than the tolerance - the attached
/            values are still there, so the caller decides whether to use them
/   `missing no reference row at or before the event for its key: every
/            attached column is null, staleness is null
/ A null tolerance (0Nn) means no limit: nothing is ever stale.
/ .
/ The reference table need not be sorted - this sorts its own copy by
/ (keys, ref_time), stably, so of two rows with the same ref_time the later
/ one in the table prevails. The events need not be sorted either.
/ @param refs reference rows: the key columns, ref_time and every column to attach
/ @param events the events: the key columns (same names) and event_time
/ @param spec dict: `keys (symbol list), `ref_time (refs' time column),
/   `event_time (events' time column), `attach (a dict new name!refs column,
/   or a symbol list to attach under their own names), `tolerance (timespan or 0Nn)
/ @return events, then attached columns, staleness, status
/ @throws error naming every missing spec key, or every missing column of refs
/   or events, a keyed events table, a result column that clashes with an events column, a
/   tolerance that is not one timespan, or a negative one
/ @eg .qf.mkt.lookup[([] sym:`a`a; time:2026.10.01D10:00:00 2026.10.01D10:00:05; mid:1 2f);([] sym:enlist `a; time:enlist 2026.10.01D10:00:07);`keys`ref_time`event_time`attach`tolerance!(enlist `sym;`time;`time;enlist[`mid]!enlist `mid;0D00:00:10)]  ->  ([] sym:enlist `a; time:enlist 2026.10.01D10:00:07; mid:enlist 2f; staleness:enlist 0D00:00:02; status:enlist `ok)
.qf.mkt.lookup:{[refs;events;spec]
    miss:.qf.mkt.spec_keys except key spec;
    if[count miss; '"asof.lookup: spec is missing ",", " sv string miss];
    ks:(),spec`keys;
    attach:spec`attach;
    if[not 99h=type attach; attach:(attach,())!attach,()];
    tol:spec`tolerance;
    / an atom: a timespan vector passed the type test and failed later with a bare 'type (#3265)
    if[not -16h=type tol; '"asof.lookup: tolerance must be a timespan atom (0Nn for none)"];
    if[(not null tol)&tol<0D; '"asof.lookup: tolerance must not be negative"];
    / under the name the other refusals use: qasof_ was retired (#3401)
    .qf.util.require_cols[`asof.lookup;`refs;refs;distinct ks,spec[`ref_time],value attach];
    .qf.util.require_cols[`asof.lookup;`events;events;distinct ks,spec`event_time];
    / a keyed table passed the column check and then failed `flip events` with a bare error (#3401)
    if[99h=type events; '"asof.lookup: events must be an unkeyed table - pass 0!events"];
    clash:((key attach),.qf.mkt.result_cols) inter cols events;
    if[count clash; '"asof.lookup: result columns already in events: ",", " sv string clash];
    n:count attach;
    / Temporary names (qasof_*) are not ones a caller names a column.
    tmp:`$"qasof_a",/:string til n;
    tt:`qasof_t;
    rt:`qasof_rt;
    names:(key attach),.qf.mkt.result_cols;
    / No events: the typed empty shape, built without aj or `,'` - PeachQ gives
    / () for an aj on an empty left and for `,'` of two empty tables.
    if[0=count events;
        :flip (flip events),names!((0#'refs each value attach),(enlist `timespan$()),enlist `symbol$())];
    r:?[refs;();0b;((ks,tt,rt,tmp)!(ks,spec[`ref_time],spec[`ref_time],value attach))];
    / A null ref_time sorts FIRST, so aj would match it for any event with no
    / earlier valid row and attach its values while status says missing (#1251):
    / a row with no time prevails at no instant, so it is dropped.
    / a table already in (keys, ref_time) order - an arranged buffer, a partition - is searched as it is: no copy, no sort, and the
    / key column keeps its attribute; xasc is stable, so an ordered table is exactly what it would return (#3102)
    if[any null r tt; r:r where not null r tt];
    if[not .qf.mkt.in_order[r;ks,tt]; r:(ks,tt) xasc r];
    probe:?[events;();0b;((ks,tt)!(ks,spec`event_time))];
    j:aj[ks,tt;probe;r];
    staleness:(events spec`event_time)-j rt;
    status:?[null j rt;`missing;?[(not null tol)&staleness>tol;`stale;`ok]];
    flip (flip events),names!(j each tmp),(enlist staleness),enlist status}

\d .
