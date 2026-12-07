/ reference_persistent.q - the anti-spoof mid weighted by how long a level has rested: `anti_spoof_persistent` (.qetl.reference, #3041).
/ .
/ anti_spoof (reference_library.q, #3017) weights VENUES by the volume that traded on them and takes each venue's mid as the transform
/ gave it. A spoofed level - size shown for a moment and pulled - still moves that venue's mid. This combine is a SEPARATE, opt-in one
/ (anti_spoof is untouched, so the two price the same books side by side): the venue's mid is rebuilt from its LADDERS, each level
/ counting only as much as it has RESTED.
/ .
/ THE VENUE MID. At an instant t, read the venue's snapshots (the books it published; each is the whole book until the next arrives)
/ in the trailing window [t - persist_window, t] - plus the snapshot in force at the window's start. For
/ each level of the latest snapshot (the book in force at t), on each side:
/ .
/   age      how long that exact price has been continuously present on that side: back from the latest snapshot while every consecutive
/            snapshot still holds the price, to the time of the earliest snapshot of that run, measured up to t (persist_window is at least tau, so a level already resting at the window's
/            start has full weight whatever its exact age). A price missing from any snapshot restarts the age from the next one, so a level that
/            appeared and vanished, then came back, starts again. A level the latest snapshot does not hold has no weight at all.
/   weight   size x min(1; age / tau): a level counts fully once it has rested tau, and in proportion before.
/   capped   the weight limited to a cap, so one level cannot dominate the venue: `level_cap` when given (an absolute size), else the
/            `level_quantile` of the venue's own positive weights at this instant, both sides together, nearest rank (ceiling(q x n)-th
/            smallest). The cap bounds what one level contributes, however large it was shown.
/ .
/ A side's price is its levels' prices weighted by those capped weights; a side with no weight left - nothing has rested - is null, and
/ the venue's mid is the average of the sides, null unless both are. NEVER a fallback to the displayed top: a venue with no persistent
/ liquidity has no price at that instant, and is left out of the blend (its volume weight is then not live).
/ .
/ THE VENUES' WEIGHTS are anti_spoof's, by the same code (.qetl.reference.volume_priced): the decayed volume that traded in the combine's
/ own `window`, `half_life`, `min_volume`, `cap`, parameters of the same names and meanings, null below min_volume.
/ .
/ THE READ. The snapshots are a table registered one date at a time (add_books) and read like the market: by its declared sort
/ (sym, venue, ..., clock), two bisections per (sym, venue) run give the rows of the window, and the ladders are indexed
/ by those rows' positions - no where beyond the date, no column copied, so a date-only select of a mapped partition stays mapped and the heap
/ follows the window's rows, never the table. The window is read a chunk of instants at a time (`persist.chunk_rows` rows) so the memory is a chunk's
/ ladders and the answer. COST per (instant, venue): the snapshots in the window x the levels of the latest one (age walks back one
/ snapshot at a time while any level is still resting, and stops early when none is); two bisections of O(log run) reads to find them.
/ .
/ MIDNIGHT AND CLOCKS, as anti_spoof's: a window that crosses a date is priced only when EVERY date it touches is registered - else the
/ instant is null and .qetl.reference.unpriced says why - and the table must be sorted on the clock of the instant priced
/ (source_time), refused by name otherwise. A snapshot in force at the window's start that is stored in an UNREGISTERED earlier
/ partition only under-claims: its levels count from the first snapshot read, never longer.

\d .

/ How many snapshot rows of the books this process has indexed for persistence: the proof a read costs the window's rows (a test reads it
/ before and after, as .qetl.mapped.win.rows_read).
.qetl.reference.persist.rows_read:0

/ Snapshot rows held at a time while pricing: instants are read in chunks cut to hold at most this many.
.qetl.reference.persist.chunk_rows:200000

/ The columns of a snapshot table beyond its declared sort.
.qetl.reference.persist.ladders:`bid_prices`bid_sizes`ask_prices`ask_sizes

/ The levels of one ladder that are a price with a positive size.
/ @param prices the ladder's prices
/ @param sizes the ladder's sizes
/ @return a dictionary p, s of floats
/ @eg .qetl.reference.persist.levels[1 2 0n 4f;3 0 5 6f]`p  ->  1 4f
/ @private
.qetl.reference.persist.levels:{[prices;sizes]
    p:"f"$prices;
    s:"f"$sizes;
    k:where (not null p) & (not null s) & s>0f;
    `p`s!(p k;s k)}

/ The levels of the latest snapshot on one side, with the share of each that has rested.
/ @param tau how long a level must rest to count fully
/ @param at the instant priced
/ @param t the snapshots' times, ascending, none after at: the earliest may be the one in force at the window's start
/ @param prices a ladder per snapshot, the latest last
/ @param sizes the ladder's sizes, the same shape
/ @return a dictionary p, s, w: the latest snapshot's levels' prices, sizes and persistence share min(1; age / tau)
/ @eg .qetl.reference.persist.side[0D00:00:10;2026.09.17D10:00:10;2026.09.17D10:00:00 2026.09.17D10:00:08;(100 101f;enlist 100f);(1 1f;enlist 1f)]`w  ->  enlist 1f
/ @private
.qetl.reference.persist.side:{[tau;at;t;prices;sizes]
    m:count t;
    lv:.qetl.reference.persist.levels[prices m-1;sizes m-1];
    p:lv`p;
    start:(count p)#t m-1;
    alive:(count p)#1b;
    j:m-2;
    / back through the snapshots while any level is still resting: a snapshot that lacks a price ends that price's run
    while[(j>=0) and any alive;
        alive:alive & p in (.qetl.reference.persist.levels[prices j;sizes j])`p;
        start:?[alive;t j;start];
        j-:1];
    age:"f"$at-start;
    rested:age%"f"$tau;
    lv,enlist[`w]!enlist 1f&rested}

/ The bid and the ask of one venue at one instant from its snapshots in the window.
/ @param par the parameters: tau, level_quantile, level_cap
/ @param at the instant priced
/ @param t the snapshots' times, ascending, the earliest may be the one in force at the window's start
/ @param bp bid prices, a ladder per snapshot
/ @param bs bid sizes
/ @param ap ask prices
/ @param as_ ask sizes
/ @return a two-element float list: bid, ask - each null when nothing on the side has rested
/ @eg .qetl.reference.persist.unit[`tau`level_quantile`level_cap!(0D00:00:10;1f;0n);2026.09.17D10:00:10;2026.09.17D10:00:00 2026.09.17D10:00:08;(100 99f;enlist 100f);(1 1f;enlist 1f);(101 102f;enlist 101f);(1 1f;enlist 1f)]  ->  100 101f
/ @private
.qetl.reference.persist.unit:{[par;at;t;bp;bs;ap;as_]
    b:.qetl.reference.persist.side[par`tau;at;t;bp;bs];
    a:.qetl.reference.persist.side[par`tau;at;t;ap;as_];
    eb:(b`s)*b`w;
    ea:(a`s)*a`w;
    live:asc (eb,ea) where 0f<eb,ea;
    / nearest rank: the ceiling(q x n)-th smallest
    nth:ceiling (par`level_quantile)*count live;
    cap:$[not null par`level_cap; par`level_cap; count live; live nth-1; 0w];
    side:{[cap;p;e] w:cap&e; $[0f<sum w; (sum p*w)%sum w; 0n]};
    (side[cap;b`p;eb];side[cap;a`p;ea])}

/ Where each probe's window lies in one partition, by two bisections: the row in force at the window's start (or the run's first row after
/ it) and the rows up to the instant.
/ @param o the table's declared sort
/ @param tb the partition, arranged
/ @param sy the sym of each probe
/ @param venue the venue of each probe
/ @param at the instant of each probe
/ @param window how far back from the instant the window starts
/ @return table from_ix, rows: the first row and how many, 0 where the run has no row at or before the instant
/ @eg .qetl.reference.persist.plan[`sym`source`source_time;.qetl.mapped.arrange[`sym`source`source_time;([] sym:2#`a; source:2#`x; source_time:2026.09.17D10:00:00 2026.09.17D10:00:05)];enlist `a;enlist `x;enlist 2026.09.17D10:00:06;0D00:00:03]`rows  ->  enlist 2
/ @private
.qetl.reference.persist.plan:{[o;tb;sy;venue;at;window]
    k:count at;
    none:([] from_ix:k#0; rows:k#0);
    if[(0=count tb) or 0=k; :none];
    ks:-1_o;
    run:(ks xkey .qetl.mapped.runs[o;tb;distinct sy]) flip ks!(sy;venue);
    lo:0^run`lo;
    hi:0^run`hi;
    col:tb last o;
    e:(.qetl.mapped.after[col;lo;hi;at])-1;
    s:(.qetl.mapped.after[col;lo;hi;at-window])-1;
    has:(hi>lo) & e>=lo;
    / a run's null time sorts first and is no snapshot
    at_e:where has;
    has[at_e]:not null .qetl.mapped.plain col e at_e;
    from_ix:lo|s;
    ([] from_ix:from_ix; rows:?[has;(e-from_ix)+1;0])}

/ The snapshots of some probes in one partition, indexed.
/ @param o the table's declared sort
/ @param tb the partition
/ @param pl the partition's plan for ALL probes
/ @param ix the probes to read
/ @return table u (the probe), t, bp, bs, ap, as_: a row per snapshot
/ @eg count .qetl.reference.persist.take[`sym`source`source_time;.qetl.mapped.arrange[`sym`source`source_time;([] sym:enlist `a; source:enlist `x; source_time:enlist 2026.09.17D10:00:00; bid_prices:enlist enlist 1f; bid_sizes:enlist enlist 1f; ask_prices:enlist enlist 2f; ask_sizes:enlist enlist 1f)];([] from_ix:enlist 0; rows:enlist 1);enlist 0]  ->  1
/ @private
.qetl.reference.persist.take:{[o;tb;pl;ix]
    c:(pl`rows) ix;
    tot:sum c;
    if[0=tot; :([] u:`long$(); t:`timestamp$(); bp:(); bs:(); ap:(); as_:())];
    .qetl.reference.persist.rows_read+:tot;
    own:where c;
    pos:(((pl`from_ix) ix) own)+(til tot)-((sums c)-c) own;
    / the ladders are indexed by the rows of the window: a mapped nested column pays those rows' pages
    ([] u:ix own; t:.qetl.mapped.plain (tb last o) pos; bp:(tb`bid_prices) pos; bs:(tb`bid_sizes) pos; ap:(tb`ask_prices) pos; as_:(tb`ask_sizes) pos)}

/ The snapshots a probe keeps: ascending in time, null times dropped, and of those at or before the window's start only the latest, which is in
/ force there. (Its own time stays: a level resting since before the window is at least window >= tau old, and weighs fully either way.)
/ @param rows table u, t, bp, bs, ap, as_
/ @param t0 the window's start of each probe, indexed by u
/ @return the rows kept, sorted by u and t
/ @eg count .qetl.reference.persist.cut[([] u:3#0; t:2026.09.17D10:00:00 2026.09.17D10:00:01 2026.09.17D10:00:05; bp:3#enlist enlist 1f; bs:3#enlist enlist 1f; ap:3#enlist enlist 2f; as_:3#enlist enlist 1f);enlist 2026.09.17D10:00:02]  ->  2
/ @private
.qetl.reference.persist.cut:{[rows;t0]
    r:`u`t xasc select from rows where not null t;
    u:r`u;
    tm:r`t;
    early:tm<=t0 u;
    drop:early & (u=next u) & (next tm)<=t0 u;
    r:r where not drop;
    r}

/ One chunk of probes priced: their snapshots read from every partition, cut to the window, and each probe's bid and ask taken from them.
/ @private
/ @param c a dictionary: o, parts, pls (the plan of every probe in each partition), t0 (each probe's window start), par, at
/ @param ix the probes of the chunk
/ @return a table u, bid, ask
.qetl.reference.persist.chunk:{[c;ix]
    rows:raze {[c;ix;d] .qetl.reference.persist.take[c`o;(c`parts) d;(c`pls) d;ix]}[c;ix] each key c`parts;
    r:.qetl.reference.persist.cut[rows;c`t0];
    g:group r`u;
    res:{[c;r;i] .qetl.reference.persist.unit[c`par;(c`at) r[`u] first i;r[`t] i;r[`bp] i;r[`bs] i;r[`ap] i;r[`as_] i]}[c;r] each value g;
    ([] u:key g; bid:res[;0]; ask:res[;1])}

/ The rows of every probe's window in each registered partition: two bisections each, over the probes whose window touches the date
/ or a date within .qetl.reference.skew of it.
/ @param o the table's declared sort
/ @param parts the registered partitions, date -> table
/ @param psy the sym of each probe
/ @param pve the venue of each probe
/ @param pat the instant of each probe
/ @param w how far back from the instant the window starts
/ @return a dictionary date -> table from_ix, rows, one row per probe
/ @eg .qetl.reference.persist.plans[`sym`source`source_time;(`date$())!();`symbol$();`symbol$();`timestamp$();0D00:05]  ->  (`date$())!()
/ @private
.qetl.reference.persist.plans:{[o;parts;psy;pve;pat;w]
    (key parts)!{[o;parts;psy;pve;pat;w;d]
        tb:parts d;
        if[0<count tb; .qetl.mapped.require_arranged[`books;o;tb]];
        / a snapshot is stored by its receipt date: a window reads the partitions within the skew of the dates it touches (#3197)
        hit:where ((`date$pat-w)<=d+.qetl.reference.skew) & (`date$pat)>=d-.qetl.reference.skew;
        pl:.qetl.reference.persist.plan[o;tb;psy hit;pve hit;pat hit;w];
        full:([] from_ix:(count pat)#0; rows:(count pat)#0);
        update from_ix:@[from_ix;hit;:;pl`from_ix], rows:@[rows;hit;:;pl`rows] from full}[o;parts;psy;pve;pat;w] each key parts}

/ The venue bid and ask of each (sym, venue, instant) from the snapshots registered under a table's name.
/ @param who the variant, for the message
/ @param name the snapshot table's name (add_books)
/ @param par the parameters: persist_window, tau, level_quantile, level_cap
/ @param sy the sym of each row
/ @param venue the venue of each row
/ @param at the instant of each row
/ @return table bid, ask, held: a row per input row; held is 0b where a date the window needs is not registered (.qetl.reference.held: never priced from the part held)
/ @throws error when the table is not registered, is not sorted on the clock of the instants, or is not arranged
/ @eg count .qetl.reference.persist.prices[`eg;`absent_books;()!();`symbol$();`symbol$();`timestamp$()]  ->  0
/ @private
.qetl.reference.persist.prices:{[who;name;par;sy;venue;at]
    k:count at;
    if[0=k; :([] bid:`float$(); ask:`float$(); held:`boolean$())];
    parts:.qetl.reference.books_partitions[who;name];
    o:.qetl.reference.require_clock[who;name;"books"];
    w:par`persist_window;
    held:.qetl.reference.held[key parts;`date$at-w;`date$at];
    / one probe per distinct (sym, venue, instant) the held windows ask for
    asked:flip (sy;venue;at);
    probes:distinct asked where held;
    n:count probes;
    got:`bid`ask!(n#0n;n#0n);
    if[n>0;
        psy:probes[;0];
        pve:probes[;1];
        pat:probes[;2];
        pls:.qetl.reference.persist.plans[o;parts;psy;pve;pat;w];
        cnt:sum (value pls)@\:`rows;
        / chunks of probes whose rows together fit chunk_rows, so a day of instants over a dense book never holds the day's ladders
        chunk:0|((sums cnt)-1) div .qetl.reference.persist.chunk_rows;
        c:`o`parts`pls`t0`par`at!(o;parts;pls;pat-w;par;pat);
        res:raze {[c;chunk;g] .qetl.reference.persist.chunk[c;where chunk=g]}[c;chunk] each distinct chunk;
        got:`bid`ask!(@[n#0n;res`u;:;res`bid];@[n#0n;res`u;:;res`ask])];
    ix:probes?asked where held;
    `bid`ask`held!(@[k#0n;where held;:;(got`bid) ix];@[k#0n;where held;:;(got`ask) ix];held)}

/ Register one date's partition of a table of order-book snapshots: the date-only select of a mapped partition of market_data, or a table in memory,
/ arranged by its declared sort, carrying the four ladders. A window is priced only when every date it touches, and the .qetl.reference.skew after, is registered.
/ @param name the table's name, as the combine's `books` parameter
/ @param date the partition's date
/ @param tb the partition: the declared sort's columns and bid_prices, bid_sizes, ask_prices, ask_sizes
/ @return name
/ @throws error naming the columns tb lacks
/ @eg .qetl.reference.add_books[`eg_books;2026.09.17;([] sym:`symbol$(); source:`symbol$(); source_time:`timestamp$(); bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:())]  ->  `eg_books
.qetl.reference.add_books:{[name;date;tb]
    if[not (-14h=type date) and 98h=type tb; '"reference: add_books takes a date and the partition's table"];
    need:.qetl.reference.persist.ladders;
    if[count miss:need except cols tb; '"reference: the books of ",string[name]," need the ladders ",(", " sv string need),", and the partition of ",string[date]," lacks ",", " sv string miss];
    .qetl.reference.add_trades[name;date;tb]}

/ Take a books table's partitions back out.
/ @param name the books table's name
/ @return name
/ @eg .qetl.reference.drop_books `eg_books  ->  `eg_books
.qetl.reference.drop_books:{[name] .qetl.reference.drop_trades name}

/ The partitions registered for a books table: date -> table.
/ @param who the variant, for the message
/ @param name the table's name
/ @return the dictionary
/ @throws error when none is registered
/ @eg {.qetl.reference.add_books[`eg_books;2026.09.17;([] sym:`symbol$(); source:`symbol$(); source_time:`timestamp$(); bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:())]; count .qetl.reference.books_partitions[`eg;`eg_books]}[]  ->  1
.qetl.reference.books_partitions:{[who;name]
    if[not name in key .qetl.reference.tables; '"reference: ",string[who]," reads the books table ",string[name],", but no partition of it is registered - .qetl.reference.add_books[name;date;table], one per date a window can touch or its rows be received on"];
    first .qetl.reference.tables name}

/ Refuse anti_spoof_persistent parameters that are not acceptable: anti_spoof's, and its own, each by name.
/ @param who the variant, for the message
/ @param params the completed parameters
/ @return ::
/ @throws error naming the variant and the parameter
/ @eg .qetl.reference.check_persistent[`eg;(.qetl.reference.combine_defaults `anti_spoof_persistent)]  ->  ::
.qetl.reference.check_persistent:{[who;params]
    .qetl.reference.check_volume_params[who;params];
    if[not -11h=type params`books; '"reference: ",string[who],"'s books must be the name of a table"];
    .qetl.reference.require_span[who;`tau;params`tau];
    .qetl.reference.require_span[who;`persist_window;params`persist_window];
    if[(params`persist_window)<params`tau; '"reference: ",string[who],"'s persist_window must be at least tau, or no level could ever rest long enough to count fully: ",string[params`persist_window]," against ",string params`tau];
    .qetl.reference.require_share[who;`level_quantile;params`level_quantile];
    lc:params`level_cap;
    if[not (-9h=type lc) and (null lc) or lc>0f; '"reference: ",string[who],"'s level_cap must be a float above zero, or null for the level_quantile to govern, not ",string lc];
    / a table the plant declares is held to the clock now; any other, when it is first read
    if[(params`books) in exec table from .qetl.plant.sort_rules; .qetl.reference.require_clock[who;params`books;"books"]]}

/ The price of each instant: each live venue's mid from its persistent ladders, the venues weighted as anti_spoof weights them.
/ @param tid the instant each book belongs to
/ @param px the books: bid, ask, source, sym, at
/ @param n the number of instants
/ @param params the completed parameters
/ @return table bid, ask, mid: one row per instant
/ @eg {.qetl.reference.add_trades[`eg_trades;2026.09.17;([] sym:`symbol$(); venue:`symbol$(); source_time:`timestamp$(); size:`float$())]; .qetl.reference.add_books[`eg_books;2026.09.17;([] sym:`symbol$(); source:`symbol$(); source_time:`timestamp$(); bid_prices:(); bid_sizes:(); ask_prices:(); ask_sizes:())]; `.qetl.plant.sort_rules upsert ([] table:3#`eg_trades; column:`sym`venue`source_time; att:`p``); `.qetl.plant.sort_rules upsert ([] table:3#`eg_books; column:`sym`source`source_time; att:`p``); count .qetl.reference.persistent_priced[enlist 0;([] bid:enlist 1f; ask:enlist 2f; source:enlist `x; sym:enlist `a; at:enlist 2026.09.17D10:00:00);1;(.qetl.reference.combine_defaults `anti_spoof_persistent),`trades`books!`eg_trades`eg_books]}[]  ->  1
.qetl.reference.persistent_priced:{[tid;px;n;params]
    pr:.qetl.reference.persist.prices[`anti_spoof_persistent;params`books;params;px`sym;px`source;px`at];
    seen:update bid:pr`bid, ask:pr`ask from px;
    r:.qetl.reference.volume_priced[`anti_spoof_persistent;tid;seen;n;params];
    / a window with a date the snapshots were not registered for is not priced, and says so beside the trades' reasons
    unheld:not pr`held;
    why:([] sym:(px`sym) where unheld; at:(px`at) where unheld; reason:(count where unheld)#enlist "a date the window needs is not registered for ",string[params`books]," - one it touches, or one up to .qetl.reference.skew after, where its late receipts are");
    .qetl.reference.unpriced:.qetl.reference.unpriced,why;
    bad:tid where unheld;
    update bid:?[i in bad;0n;bid], ask:?[i in bad;0n;ask], mid:?[i in bad;0n;mid] from r}

.qetl.reference.add_combine[`anti_spoof_persistent;`source`sym`at;
    `trades`window`half_life`min_volume`cap`books`tau`persist_window`level_quantile`level_cap!(`crypto_public_trades;0D00:05:00;0D00:01:00;0f;1f;`market_data;0D00:00:30;0D00:05:00;0.9;0n);
    .qetl.reference.check_persistent;
    .qetl.reference.persistent_priced];

\d .
