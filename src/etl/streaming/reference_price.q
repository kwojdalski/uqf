/ reference_price.q - reference prices from the market stream, by time regime (.qpipe.job.reference_price, #3009).
/ .
/ Reads `market_data`; publishes `reference_price`: for every definition declared with .qetl.refprice.define (src/etl/core/refprice.q),
/ one row per instant its rules produce a price for - every book change, the ticks of a clock-aligned grid, or the last change in each
/ interval - with the rule that produced it and the definition's config_id. The table is independent of any markout.
/ .
/ HOW IT RUNS. The books of each definition's instrument are held in a bounded buffer, trimmed to what its rules can still read (the
/ longest window and staleness). Every `period`, each definition produces what is FINAL: the instants up to `lateness` ago, because a book
/ stamped by its venue reaches the plant a few tens of milliseconds after the instant it is for. That is the same core the backfill
/ runs (.qetl.refprice.rows over a reader of the HDB), so a live row and a refilled row for the same books are the same row. A window
/ across a regime change is priced by the rule of its end instant; a throttled rule is produced only through its last whole interval.
/ .
/ WHAT A RESTART LOSES. The buffer is this process's memory, and the instants before the restart are the backfill's to fill: the job
/ starts producing at the instant it starts, with the books that arrive from then on (the first windows after a restart cover only
/ them, which is short, not wrong). hdb_reference_price_backfill (src/etl/workers/hdb_reference_price_backfill.q) refills a range.
/ .
/ Loaded by src/etl/init.q in any q process: nothing here touches TorQ.
/ `time` is not published - .u.upd stamps its own (invariant 1); the instant a price is for is `source_time`.

\d .

/ Where rows go. A stub until .qetl.job.stream.wire points it at the tickerplant
/ (the runner) or at a recorder (a test). Never call .u.upd from here.
.qpipe.job.reference_price.publish:.qetl.job.stream.unwired `reference_price;

/ The shape of the books the job reads, as the plant declares them.
.qpipe.job.reference_price.market_data:.qetl.plant.shape `market_data

/ How long after an instant its books are taken to be complete: a venue's stamp reaches the plant a little after the instant.
.qpipe.job.reference_price.lateness:0D00:00:00.250

/ The clock: a function, so a test stands another in.
.qpipe.job.reference_price.now:{[] .z.p}

/ The live state of each definition: its buffer of books and the instant through which each rule's output has been produced.
/ A state is stored enlisted: a dictionary of tables kept under a key would be flipped, with its peers, into a table.
.qpipe.job.reference_price.live:(`symbol$())!()

/ A definition's state, started when it first sees a book: at the clock's instant, or the book's stamp when that is just before it.
/ @param name a defined reference price
/ @param books market_data rows
/ @return the state
/ @private
.qpipe.job.reference_price.state_of:{[name;books]
    if[name in key .qpipe.job.reference_price.live; :first .qpipe.job.reference_price.live name];
    shape:.qetl.mapped.arrange[.qetl.mapped.market_order[];0#(.qetl.refprice.columns name)#books];
    / the clock, or the first book's own stamp when it is within `lateness` of it: a book that arrived while the job ran is for an
    / instant the job was there for, and starting after it would lose that instant (an older one is a replay, still not produced)
    n:.qpipe.job.reference_price.now[];
    .qetl.refprice.live.start[name;(n-.qpipe.job.reference_price.lateness)|(min books`source_time)&n;shape]}

/ Take a batch of books into each definition's buffer. Nothing is published here: what is final is decided by the clock, on the timer.
/ @param t the table the batch arrived on
/ @param x the rows, as a table
/ @return nothing
.qpipe.job.reference_price.on_batch:{[t;x]
    if[not t=`market_data; :()];
    if[0=count x; :()];
    {[x;name]
        d:.qetl.refprice.def name;
        books:select from x where sym=d`sym;
        if[count books;
            st:.qpipe.job.reference_price.state_of[name;books];
            st:.qetl.refprice.live.add[st;(.qetl.refprice.columns name)#books];
            .qpipe.job.reference_price.live[name]:enlist st]}[x] each key .qetl.refprice.defs;
    }

/ The definitions that refused on their last tick, name -> the refusal: said once until it changes, so a definition that stays refused
/ (a restart before the first book on its clock) is one line, not four a second.
.qpipe.job.reference_price.refused:(`symbol$())!()

/ Produce what is final: each definition's instants up to `lateness` ago. The state moves on BEFORE publishing, as the other jobs'
/ do - the books will not be redelivered, so a failed publish must not also lose them. One definition's refusal is its own: the others
/ are produced this tick, and every refusal is logged, each when it first happens or changes.
.qpipe.job.reference_price.on_timer:{[]
    upto:.qpipe.job.reference_price.now[]-.qpipe.job.reference_price.lateness;
    names:key .qpipe.job.reference_price.live;
    errs:names!{[upto;name]
        .[{[upto;name]
            r:.qetl.refprice.live.step[first .qpipe.job.reference_price.live name;upto];
            .qpipe.job.reference_price.live[name]:enlist r`state;
            if[count r`rows; .qpipe.job.reference_price.publish[`reference_price;r`rows]];
            ""};(upto;name);{[e] e}]}[upto] each names;
    bad:where 0<count each errs;
    fresh:bad where not {[e;n] (.qpipe.job.reference_price.refused n)~e n}[errs] each bad;
    {[errs;n] .qetl.log.ch.err[`lifecycle;"a definition refused";`job`definition`error!(`reference_price;n;errs n)]}[errs] each fresh;
    .qpipe.job.reference_price.refused:bad!errs bad;
    / every tick, though logged once: nothing is thrown, so the runner would count a job that publishes nothing as healthy
    if[count bad; .[.qetl.stream_health.record;(`reference_price;0b;"; " sv {[errs;n] string[n],": ",errs n}[errs] each bad);::]];
    }

\d .

/ The process registry is read from this declaration: `procname` is the
/ process that runs it, and `start_with_all` whether `uqs start all` starts it
/ (absent: on demand, until the connection budget has room).
.qetl.job.stream.define[`reference_price;`procname`subscribe_to`outputs`on_batch`period`on_timer`note`state`ephemeral!(
    `reference_price1;
    enlist `market_data;
    enlist `reference_price;
    .qpipe.job.reference_price.on_batch;
    0D00:00:00.250;
    .qpipe.job.reference_price.on_timer;
    "reference prices from market_data by time regime - the definitions declared with .qetl.refprice.define, each rule's venues and method (a variant at the instant, or a twap, median or ewma over a trailing window) produced on every book change, on a clock grid or throttled; on demand, in no profile, and a definition's history is the backfill's";
    enlist `live;
    "the buffer of books and the instants produced are this process's memory; a restart resumes from the clock and hdb_reference_price_backfill fills what it missed")];
