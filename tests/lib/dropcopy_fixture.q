// dropcopy_fixture.q - the drop-copy pipeline's doubles for the suites (.qt.fixture.dropcopy, #3091, #3092).
// .
// Several suites need the same run: the synthetic source's book-driven messages, decoded by the decoder, into
// order_events. This file drives the REAL jobs - dropcopy_synth, dropcopy_decoder, order_lifecycle - with a
// recorder standing in for the tickerplant, so what a suite checks is the jobs' own output and not a copy of it.
// Every name is a fully qualified .qt.fixture.dropcopy name; the jobs' state is reset around each use.

// One (table; rows) pair per publish call, in call order, for the job last wired.
.qt.fixture.dropcopy.published:()

// The recorder: what .qetl.job.stream.wire replaces a job's publish with.
// @param t the table
// @param x the rows
// @return the row count, as publish does
.qt.fixture.dropcopy.recorder:{[t;x] `.qt.fixture.dropcopy.published set .qt.fixture.dropcopy.published,enlist (t;x); count x}

// Every row published onto a table since the last reset, as one table, or () when none.
// @param t the table
.qt.fixture.dropcopy.rows_of:{[t]
    p:.qt.fixture.dropcopy.published;
    $[count s:p[;1] where t=p[;0]; (,/) s; ()]}

// Reset a job's state, empty the recorder and wire the job to it.
// @param job the job
.qt.fixture.dropcopy.ready:{[job]
    .qetl.job.stream.reset job;
    `.qt.fixture.dropcopy.published set ();
    .qetl.job.stream.wire[job;.qt.fixture.dropcopy.recorder];}

// Put every drop-copy job back as it was found.
.qt.fixture.dropcopy.restore:{[] .qetl.job.stream.reset each `dropcopy_synth`dropcopy_decoder`order_lifecycle;}

// An id the synthetic source gives in the fixture's run: its session (the instant of the book's first update, when
// the run's first parent opens) before the id a parent numbers - "V0-0" is the first parent's first child.
// @param x the id as .qpipe.job.dropcopy_synth.parent writes it
// @return the id as the run publishes it
.qt.fixture.dropcopy.id:{[x] (.qpipe.job.dropcopy_synth.session_of 2026.10.09D09:00:01),x}

// n book updates of one (venue, sym), a second apart from 2026.10.09D09:00:01 (a parent's course ends at its book, so its reports start inside the hour), the bid rising a unit a second.
// @param n the number of updates
// @return crypto_book rows as the plant delivers them, `time` first
.qt.fixture.dropcopy.book:{[n]
    i:til n;
    t:2026.10.09D09:00:01+1000000000*i;
    ([] time:t+2000000; source_time:t; venue:n#`xsim; sym:n#`BTC;
        bid_prices:(62000f+i),'61999f; bid_sizes:n#enlist 1 2f; ask_prices:(62001f+i),'62002f; ask_sizes:n#enlist 1 2f)}

// The kafka_message rows the synthetic source publishes for n book updates, a parent for each.
// @param n the number of book updates
// @return kafka_message rows with `time` (the broker's time and two milliseconds)
.qt.fixture.dropcopy.messages:{[n]
    .qt.fixture.dropcopy.ready `dropcopy_synth;
    was:.qpipe.job.dropcopy_synth.every;
    .qpipe.job.dropcopy_synth.every:1;
    r:@[{.qpipe.job.dropcopy_synth.on_batch[`crypto_book;x]; (1b;::)};.qt.fixture.dropcopy.book n;{(0b;x)}];
    .qpipe.job.dropcopy_synth.every:was;
    if[not first r; 'last r];
    m:.qt.fixture.dropcopy.rows_of `kafka_message;
    update time:broker_time+0D00:00:00.002 from m}

// Decode kafka_message rows with the decoder job.
// @param env the rows
// @return a dict of `events` (order_events rows, or ()) and `dead` (kafka_dead_letter rows, or ())
.qt.fixture.dropcopy.decode:{[env]
    .qt.fixture.dropcopy.ready `dropcopy_decoder;
    .qpipe.job.dropcopy_decoder.on_batch[`kafka_message;env];
    `events`dead!(.qt.fixture.dropcopy.rows_of `order_events;.qt.fixture.dropcopy.rows_of `kafka_dead_letter)}

// order_events as the plant delivers them: `time` is the broker's time and four milliseconds.
// @param events order_events rows, as the decoder publishes them
.qt.fixture.dropcopy.arrived:{[events] `time xcols update time:broker_time+0D00:00:00.004 from events}

// The order_events of n book updates, end to end: the synthetic source, then the decoder.
// @param n the number of book updates
// @return order_events rows as the plant would hold them, `time` first
.qt.fixture.dropcopy.events:{[n]
    d:.qt.fixture.dropcopy.decode .qt.fixture.dropcopy.messages n;
    .qt.fixture.dropcopy.arrived d`events}
