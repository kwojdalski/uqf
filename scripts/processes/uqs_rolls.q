/ uqs_rolls.q - a tickerplant's hourly and daily rolls count what they publish, and pass over the periods a suspended host slept through.
/ .
/ THE COUNT. A subscriber that starts during the day replays the first .stplg.msgcount messages of each open log and takes the rest live, so the
/ count must be of what was published. TorQ's timer publishes the waiting batch and counts it (.stplg.zts); its rolls publish the
/ batch and leave its count in .stplg.tmpmsgcount, and the next timer tick adds it to the count of the NEW log. From then until
/ the next roll a restarted rdb1, wdb1 or job was sent that many messages twice, and wdb1 saved them to the HDB twice. In `memorybatch the
/ rolls published rows that were never logged at all. So each roll here first does what the timer does, whatever the batching mode is, and TorQ's own flush
/ then finds nothing.
/ .
/ THE PERIODS. A tick that found more than one hourly period gone, as after a laptop's lid or a paused virtual machine, switched the plant's
/ timer off ("next period is in the past"): it went on accepting and logging rows and published none. Such a tick now rolls once into the
/ period it is in; the ones between had no rows. Days are rolled one by one, as each needs its end of day (an idle plant's days
/ are written too).
/ .
/ stp1 and sctp1 load this after TorQ's segmented tickerplant code and BEFORE segmentedtickerplant.q (VENDORED_LOAD_OVERLAY in
/ python/uqs/src/uqs/stack/procs.py). Nothing here runs per row.

/ A roll of TorQ's, after the waiting rows are published and counted as the timer would.
/ @private
.qtorq.rolls.counted:{[f;args] .stplg.ts .proc.cp[]; f . args}

/ Where the plant's day has to go from here.
/ @param x the time now, UTC
/ @return how many days to roll one by one, 0 when TorQ's own check does it
/ @private
.qtorq.rolls.days:{[x]
    if[not .eodtime.nextroll<x; :0];
    n:.eodtime.getday[x]-.eodtime.d;
    / TorQ rolls one day, and refuses when the date in UTC is two on: also a one-day roll noticed late, west of Greenwich
    $[(n>1) or .eodtime.d<("d"$x)-1; n; 0]}

/ TorQ's .stplg.checkends, which rolls the one period or day that has just ended.
/ @param f TorQ's function
/ @param x the time now, UTC
/ @private
.qtorq.rolls.checkends:{[f;x]
    if[.stplg.nextendUTC>x; :(::)];
    p:x+.eodtime.dailyadj;
    if[.stplg.nextperiod<now:.stplg.multilogperiod xbar p;
        .lg.w[`uqs_rolls;"the clock went from before ",(string .stplg.nextperiod)," to ",(string p),", as on a host that was suspended: rolling into the period of ",string now];
        .stplg.nextperiod:now; .stplg.currperiod:now-.stplg.multilogperiod];
    if[0=n:.qtorq.rolls.days x; :f x];
    data:.stplg.endofdaydata[],enlist[`p]!enlist p;
    if[.stplg.nextperiod<p; .stplg.stpeoperiod[.stplg.currperiod;.stplg.nextperiod;data;0b]];
    do[n; .stplg.endofday[.eodtime.d;@[data;`p;:;x]]];}

/ @private
.qtorq.rolls.install:{[]
    .stplg.stpeoperiod:{[f;currentpd;nextpd;data;rolllogs] .qtorq.rolls.counted[f;(currentpd;nextpd;data;rolllogs)]}[.stplg.stpeoperiod];
    .stplg.endofperiod:{[f;currentpd;nextpd;data] .qtorq.rolls.counted[f;(currentpd;nextpd;data)]}[.stplg.endofperiod];
    .stplg.endofday:{[f;date;data] .qtorq.rolls.counted[f;(date;data)]}[.stplg.endofday];
    .stplg.checkends:.qtorq.rolls.checkends[.stplg.checkends];}

if[`checkends in key `.stplg; if[not 104h=type .stplg.checkends; .qtorq.rolls.install[]]];
