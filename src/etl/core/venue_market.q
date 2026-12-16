/ venue_market.q - which market (asset class) an execution belongs to
/ (.qetl.venue, #2650).
/ .
/ `executions` is one tape for every market (executions.q), and each markout
/ dataset scores only its own market's fills. Nothing used to say which were
/ whose: the equity dataset named its venue list, and the crypto dataset
/ subtracted the equity dataset's list in three places - so a crypto process
/ loaded the equity files to be told what is not crypto. The answer belongs to
/ neither dataset, so it is here, in the core every process loads.
/ .
/ A venue belongs to exactly one market (a null venue is no venue, and in none;
/ the closed lists match without regard to case):
/ .
/   equity   a closed list - the exchanges the equity feed fills on
/   fx       a closed list - the FX feed's one venue
/   crypto   OPEN: any venue the recorder trades on (binance_spot, ...), so
/            crypto is whatever the closed lists do not claim
/ .
/ Closed markets list their venues and the open one is the remainder, because a
/ new crypto exchange is a recorder change and must not need an edit here,
/ while a new equity exchange changes what is scored and must. A venue added to
/ a closed list is therefore never also crypto.
/ .
/ WHAT WOULD OVERTURN THIS. `market_of` is a function of the venue, so it
/ cannot tell two markets apart on one venue. The day a venue carries two
/ (a broker routing equity and crypto), the answer is a `market` column on
/ `executions`, stamped by its normalizer as market_data already is (#886) and
/ added to the HDB partitions by scripts/hdb/fill.q - and
/ this file's `market_of` is then the rule that stamps it and fills the history.
/ .
/ LADDER KIND (#3125). A book's ladder is ADDITIVE (an exchange book: each
/ level is a slice, and a size Q sweeps the levels in turn) or FULL_AMOUNT (an
/ FX LP ladder: each level is a price for its WHOLE size, so Q takes the first
/ level that covers it and depth is the largest level, never a sum). market_data
/ mixes both, and its rows cannot say which, so the source's kind is declared
/ here, next to its market - a fact of the source, as its market is. A computation
/ that depends on it asks ladder_of, which refuses a source nobody declared
/ rather than guess "additive". The open market declares one kind for every
/ venue it has (a crypto venue is an exchange); a closed market names each
/ source. The arithmetic of both kinds is .qf.mkt.lob_sweep.
/ .
/ Loaded by src/etl/init.q ahead of every declaration; touches nothing else.

\d .

/ The closed markets and their venues. The one place an equity or FX venue is named.
.qetl.venue.closed:`equity`fx!(enlist `XNAS;enlist `fx)

/ The market of every venue the closed lists do not claim.
.qetl.venue.open:`crypto

/ Every market there is.
.qetl.venue.markets:(key .qetl.venue.closed),.qetl.venue.open

/ The market of each venue. The closed lists match without regard to case
/ (xnas is XNAS, an equity venue, not crypto), and a null venue is no venue:
/ its market is null, so it is in no market.
/ @param venues a symbol list of venues, as `executions`venue` (a book's `source` is the same name)
/ @return a symbol list, one market each, null for a null venue
/ @eg .qetl.venue.market_of `XNAS`fx`binance_spot  ->  `equity`fx`crypto
/ @eg .qetl.venue.market_of ``xnas  ->  ``equity
.qetl.venue.market_of:{[venues]
    names:raze {count[y]#x}'[key .qetl.venue.closed;value .qetl.venue.closed];
    claimed:raze value .qetl.venue.closed;
    m:(names,.qetl.venue.open) (lower claimed)?lower venues;
    @[m;where null venues;:;`]}

/ Which of some venues are a market's.
/ @param market equity, fx or crypto
/ @param venues a symbol list of venues
/ @return a boolean per venue
/ @throws error when the market is not one of .qetl.venue.markets
/ @eg .qetl.venue.in_market[`crypto;`XNAS`binance_spot]  ->  01b
.qetl.venue.in_market:{[market;venues]
    if[not market in .qetl.venue.markets; '"venue: no market ",string[market],"; the markets are ",", " sv string .qetl.venue.markets];
    market=.qetl.venue.market_of[venues]}

/ The venues of a CLOSED market, for a reader that has to enumerate them.
/ @param market equity or fx
/ @return a symbol list
/ @throws error when the market is open (crypto has no list) or unknown
/ @eg .qetl.venue.venues_of `equity  ->  enlist `XNAS
.qetl.venue.venues_of:{[market]
    if[market~.qetl.venue.open; '"venue: ",string[market]," is open: it is every venue the closed markets do not claim, and has no list"];
    if[not market in key .qetl.venue.closed; '"venue: no market ",string[market],"; the markets are ",", " sv string .qetl.venue.markets];
    .qetl.venue.closed market}

/ The ladder kinds a source may declare (.qf.mkt.lob_kinds, the sweep's own vocabulary).
.qetl.venue.ladder_kinds:.qf.mkt.lob_kinds

/ The ladder kind of each named market_data source. UQFFX (the synthetic top-of-book
/ quote), UQFDEPTH (the synthetic depth feed) and XNAS (the equity exchange book)
/ are additive; LPA and LPB, fx_source_adapters' worked book-levels feeds, are full_amount. A site adds its own
/ sources here: an LP ladder from fx_source_adapters' book levels (only its
/ FULL_AMOUNT levels reach market_data) is `full_amount.
.qetl.venue.ladder_sources:`UQFFX`UQFDEPTH`XNAS`LPA`LPB!`additive`additive`additive`full_amount`full_amount

/ The ladder kind of every source of a market, for a market whose sources are all
/ one kind: the open crypto market, whose venues are exchanges.
.qetl.venue.ladder_markets:(enlist `crypto)!enlist `additive

/ Private: the declared ladder kind of each book, null where neither its source nor its market declares one.
/ @private
.qetl.venue.ladder_or_null:{[markets;sources]
    if[not (count markets)=count sources; '"venue: ladder_of needs one market per source, got ",string[count markets]," and ",string count sources];
    / a source's own declaration wins over its market's
    (.qetl.venue.ladder_markets markets)^.qetl.venue.ladder_sources sources}

/ Whether each book's ladder kind is declared, by its source or its market: what a
/ streaming reader checks to set one undeclared book aside instead of refusing a
/ whole batch through .qetl.venue.ladder_of.
/ @param markets a symbol list of markets, one per book (null where the caller does not know it)
/ @param sources a symbol list of market_data sources, one per book
/ @return a boolean per book
/ @eg .qetl.venue.ladder_declared[`fx`fx`crypto;`UQFDEPTH`LP_X`binance_spot]  ->  101b
.qetl.venue.ladder_declared:{[markets;sources] not null .qetl.venue.ladder_or_null[markets;sources]}

/ The ladder kind of each book, by its source, else its market; a source neither
/ declares is refused by name, never taken for additive.
/ @param markets a symbol list of markets, one per book (null where the caller does not know it: only the source's own declaration then counts)
/ @param sources a symbol list of market_data sources, one per book
/ @return a symbol list of ladder kinds, additive or full_amount
/ @throws error naming every source with no declared ladder kind
/ @eg .qetl.venue.ladder_of[`fx`crypto;`UQFDEPTH`binance_spot]  ->  `additive`additive
/ @eg .qetl.venue.ladder_of[enlist `fx;enlist `LP_X]  ->  throws
.qetl.venue.ladder_of:{[markets;sources]
    kinds:.qetl.venue.ladder_or_null[markets;sources];
    missing:distinct sources where null kinds;
    if[count missing; '"venue: no ladder kind declared for source ",(", " sv string missing)," - declare it additive or full_amount in .qetl.venue.ladder_sources"];
    kinds}

\d .
