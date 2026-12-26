/ browse.q - the browser's one way to read a table: through getdata, under
/ the caller's query policy (.uqf.browse, #889).
/ .
/ The frontend used to send a select to the tiers as `admin`, a trusted
/ role, so querypolicy.csv never applied to the browser - the ordinary
/ reader's path ran every read unbounded and truncated afterwards. It now
/ logs in as the `browser` role, which may run this function and
/ .checkinputs.querypolicyfor and nothing else, and this turns the browser's
/ filters into a .dataaccess.getdata request. getdata runs under the
/ caller's login, so querypolicy.q holds it to the table's policy - or, for
/ a table the catalog lets the browser read with no policy of its own, to a
/ row cap (.checkinputs.unboundedpolicies).
/ .
/ WHY A FUNCTION HERE, not getdata from the frontend: getdata's filters carry
/ q functions as operators - (=;`EURUSD) - which a Python client cannot
/ send. The frontend sends operator NAMES, as it always has, and they are
/ looked up here; an unknown one is refused.
/ .
/ Loaded on every gateway with querypolicy.q (KDBSERVCODE/gateway/).

\d .uqf

/ The browser's operators, as getdata's filters spell them. "Not equal" is
/ `not in`: TorQ allows `not` only before in, within and like. `within` and
/ `notwithin` are the frontend's own spelling of a timestamp typed to fewer than
/ nine fractional digits (queries._cut_stamp, #3588): its value is the two
/ inclusive bounds of the interval the digits name, sent as `in` lists are.
browse_ops:`eq`ne`lt`le`gt`ge`in`within`notwithin!((=);(not;in);(<);(<=);(>);(>=);(in);(within);(not;within))

/ Private: a browser value as the q type its column holds. A guid arrives as
/ a char vector - kola cannot encode a Python uuid, and a str would arrive as
/ a symbol, which a guid column refuses with 'type (#1042) - so a char vector,
/ or a list of them for `in`, is parsed with "G"$. No other column type is
/ sent as chars: the frontend sends symbols as str, which kola makes symbols.
/ A timespan arrives as a one-item timespan vector - the only form kola gives
/ a value of nanoseconds, where a Python timedelta stops at the microsecond
/ (#1329) - so it, or a list of them for `in`, is unwrapped to the atom or
/ the vector the column compares with. A timestamp arrives the same way, for
/ the same reason: a Python datetime stops at the microsecond (#1371).
browse_value:{[v]
    $[10h=type v; "G"$v;
      (type v) in 12 16h; first v;
      0h<>type v; v;
      not count v; v;
      all 10h=type each v; "G"$v;
      all (type each v) in 12 16h; raze v;
      '"browse: a filter value is an atom or a list of one type, not ",.Q.s1 v]}

/ Private: one browser condition as a getdata filter pair. A float's `in` and
/ `ne` go through .uqf.like_eq: q's `=` compares floats with a tolerance and its
/ `in` exactly, so `eq 1.13` found a stored 1.1300000000000001 that `in 1.13`
/ missed and `ne 1.13` returned.
browse_pair:{[o;v]
    op:browse_ops o;
    v:browse_value[v];
    if[(o in `in`ne) and (abs type v) in 8 9 15h; :$[o=`in; (like_eq;(),v); (not;like_eq;(),v)]];
    $[`ne=o; (op 0;op 1;enlist v); `in=o; (op;(),v); `notwithin=o; (op 0;op 1;v); (op;v)]}

/ Private: which conditions bound a read's window from below. With none, the window
/ starts where the policy's maxrange says, not where the caller did.
browse_lower:{[fc;fo] where (fc in `time`date) and fo in `ge`gt`eq`in`within}

/ Private: where the window of a read with no lower bound starts, when a tier it reads
/ holds older dates - rows that are not in the answer, which nothing said - else 0Np. The
/ tiers' dates are .dataaccess.partdict's; where they are not known, older rows are assumed.
/ @param t the table
/ @param procs the tiers read
/ @param s the window's start
browse_cut:{[t;procs;s]
    oldest:@[{[t;procs] d:.dataaccess.partdict enlist[`tablename]!enlist t; min `timestamp$first each d procs inter key d}[t];(),procs;{[e] 0Np}];
    $[oldest<s; s; 0Np]}

/ PROVIDER SEMANTICS (#2055). getdata's own time bounds are the provider's, and
/ they are CLOSED at both ends (it selects `time within (starttime;endtime)`).
/ The browser's contract is the operators it was given: `ge` and `lt` are
/ [start; end), `gt` and `le` exclude the start / include the end. So the window
/ below only NARROWS what getdata reads, and every `time` condition also travels
/ as a column filter (browse_pair), which is what makes a row exactly at an
/ exclusive bound (`lt`, `gt`) come back not at all: the bound is never moved by
/ a tick, so nothing here depends on the column's precision. The window's end
/ with no `time` condition is the caller's `now`, an instant that is simply the
/ read's moment, not a boundary a neighbouring read must tile against.
/ .
/ The time window a read covers: the browser's own bounds on `time` where it
/ gave them, else the latest window the caller's policy allows. An `in` list
/ bounds it both ways, from its earliest instant to its latest (#2034): read as
/ no bound, it fetched the latest span instead, and instants older than that
/ came back as a complete-looking empty result. A list wider than the policy's
/ maxrange is then refused by the policy, as any other window is.
/ .
/ A `date` condition bounds it the same way (E05): a table only the HDB holds is
/ filterable by its partition column, and `date eq d` with no `time` condition
/ read the latest span ending now - against which no row of d could match, and
/ the answer was an empty one that looked complete. A date is the whole day,
/ [d; d+1D), as the column filter that travels with it says.
/ @param fc the filter columns
/ @param fo their operators
/ @param fv their values; a timestamp as an atom or a one-item vector, the
/   form the frontend sends one in (#1371), and an `in` list as a list of those
/ @param span how far back an open window reaches
/ @param now the window's end when none is given
/ @return (starttime;endtime)
/ @eg .uqf.browse_window[`time`sym;`ge`eq;(2026.01.01D10:00;`EURUSD);1D;2026.01.02D00:00]
browse_window:{[fc;fo;fv;span;now]
    t:where fc in `time`date;
    lo:browse_lower[fc;fo];
    hi:t where fo[t] in `le`lt`eq`in`within;
    at:{[fv;i] `timestamp$raze (),/:browse_value each fv i}[fv];
    / a `date bound covers the whole day: its start is midnight, and every end
    / but an exclusive `lt is the next midnight; `gt starts after the day
    e:$[count hi; min raze {[at;fo;fc;i] b:$[fo[i] in `in`within; max at i; min at i]; b+$[(`date=fc i) and not `lt=fo i; 1D; 0D]}[at;fo;fc] each hi; now];
    s:$[count lo; max raze {[at;fo;fc;i] b:$[fo[i] in `in`within; min at i; max at i]; b+$[(`date=fc i) and `gt=fo i; 1D; 0D]}[at;fo;fc] each lo; e-span];
    / a lower bound past `now` (or past the upper one) is an empty window, not one that ends before it starts: TorQ refuses that
    (s;e|s)}

/ Private: a string with a byte that is not UTF-8, which makes kola abort the whole
/ process (polars-arrow panics: no catching it), with each such byte as U+FFFD, as a symbol
/ is read. Valid UTF-8 is kept as it is.
/ @param x a string
/ @return the string, every ill-formed sequence one U+FFFD
browse_utf8:{[x]
    if[not any 127<"i"$x; :x];
    b:"i"$x; n:count b; i:0; o:"";
    while[i<n;
        c:b i;
        m:$[c<128;1;c<194;0;c<224;2;c<240;3;c<245;4;0];
        ok:(m>0) and (i+m)<=n;
        if[ok and m>1;
            t:b i+1+til m-1;
            ok:all t within 128 191;
            if[ok;$[c=224;ok:160<=t 0;c=237;ok:160>t 0;c=240;ok:144<=t 0;c=244;ok:144>t 0;::]]];
        $[ok;[o,:x i+til m;i+:m];[o,:"\357\277\275";i+:1]]];
    o}

/ Private: a time, second or minute column, which kola reads as a Time within one day:
/ 25:00, -00:00:01 and every infinity would be clamped, so a column holding one goes as
/ timespans, with the infinities set by hand (PeachQ's `timespan$0Wu overflows).
browse_span:{[x]
    w:0Wi; j:"i"$x; n:"n"$x;
    n[where j=w]:0Wn;
    n[where j=neg w]:-0Wn;
    $[any (not null n) and (n<0) or n>=1D; n; x]}

/ Private: a general list as kola reads it. A string is made valid UTF-8, a list in it the
/ same, and a list whose first item is a symbol vector but not every item is one - which kola
/ reads as a list of symbol lists, decoding the items after it as symbols and aborting the
/ process past the end of the buffer - goes as strings, a symbol atom too: what it cannot
/ decode it then refuses with an error. At any depth, so a column's cell and a list in a list
/ are held to it as the column is.
/ @param x a general list
/ @return the list with each item so carried
browse_list:{[x]
    x:{$[0h=type x; browse_list x; 10h=type x; browse_utf8 x; x]} each x;
    $[(11h=type first x) and not all 11h=type each x;
        {$[11h=type x; string each x; -11h=type x; string x; x]} each x;
        x]}

/ Private: an integral column with an infinity in it, as floats. kola turns
/ 0W and -0W into null on the way to Python, where they would reach the
/ browser as a missing value; 0w and -0w survive it, as inf (#1330). Only a
/ column that holds one is converted. A long column with a finite value past
/ 2^53 (an order id, #1324) is not cast whole: floats would round those ids, which
/ the browser's parseJson keeps exact (WEB-4). Nor can it go as a mixed list of
/ longs and floats (#3519): kola cannot decode a general list as a table column
/ ("Not supported nested list"), so the read is refused with the reason instead.
browse_infinity:{[x]
    if[(abs type x) in 17 18 19h; :browse_span x];
    if[10h=type x; :?[127<"i"$x;"?";x]];
    if[0h=type x; :browse_list x];
    if[not (k:abs type x) in 5 6 7h; :x];
    w:("hij"!(0Wh;0Wi;0W)) .Q.t k;
    if[not any w=abs x; :x];
    inf:(x=w) or x=neg w;
    if[(7=k) and any (not inf) and 9007199254740992<abs x;
        '"column holds an infinity and a value past 2^53: neither a float (rounds the value) nor a long (loses the infinity) column can carry both to the browser"];
    f:"f"$x;
    f[where x=w]:0w;
    f[where x=neg w]:-0w;
    f}

/ Private: browse_infinity over every column of a table.
browse_infinite:{[r] $[98h=type r; flip browse_infinity each flip r; r]}

/ The reply to a browse: its rows and the cap they were read under. The
/ gateway's wrapped autojoin (querypolicy.q) builds it for every read
/ .uqf.browse sends, whoever the caller, because getdata defers the client's
/ reply (-30!, .gw.syncexecjt) and sends the join's result: the value
/ .uqf.browse returns is then discarded.
/ @param rows the joined, policy-checked table
/ @param cap the row cap the read ran under
/ @param since where the policy's window cut the read (browse_cut), or 0Np: left out
/   then, as kola reads a null timestamp as 1970
browse_reply:{[rows;cap;since]
    r:`rows`cap!(browse_infinite rows;cap);
    $[null since; r; r,enlist[`since]!enlist since]}

/ Read a browsable table as the caller, under its query policy.
/ @param t the table
/ @param fc filter columns, symbols
/ @param fo filter operators, symbols - eq ne lt le gt ge in
/ @param fv filter values, one per column; a guid as a char vector
/ @param lim the most rows to return - and never more than the caller's
/   policy allows: the policy is the one authority on size (#928), so a read
/   asking for more is truncated to it rather than refused
/ @param procs the tiers to read, e.g. `rdb`hdb
/ @return dict: rows, at most cap, an integral column holding 0W or -0W as
/   floats so the infinity survives kola (browse_infinite); cap, the row cap the read ran under -
/   lim, or the policy's maxrows where that is lower - so the caller can tell
/   a result cut by the policy from one that is simply complete (#1255); and,
/   only when no filter gave the window a start and the tiers hold older dates,
/   since: where the window started, so the caller can say older rows were not read
/ @throws error naming an unknown operator, or the policy a request breaks
browse:{[t;fc;fo;fv;lim;procs]
    if[count bad:fo except key browse_ops;
        '"uqf.browse: unknown operator ",", " sv string bad];
    pol:.checkinputs.querypolicyfor t;
    span:$[99h=type pol; pol`maxrange; .checkinputs.policyceiling`maxrange];
    lim:$[99h=type pol; lim&pol`maxrows; lim];
    w:browse_window[fc;fo;fv;span;.z.p];
    pairs:browse_pair'[fo;fv];
    req:`tablename`starttime`endtime`sublist`procs!(t;w 0;w 1;lim;(),procs);
    if[count fc; req[`filters]:{[fc;pairs;c] pairs where fc=c}[fc;pairs] each (distinct fc)!distinct fc];
    since:$[count browse_lower[fc;fo]; 0Np; browse_cut[t;procs;w 0]];
    .uqf.browsed_since:since;
    / set while getdata builds its join, which then builds the reply (querypolicy.q's autojoin)
    .uqf.browsing:1b;
    r:@[.dataaccess.getdata;req;{[e] .uqf.browsing:0b; 'e}];
    .uqf.browsing:0b;
    .uqf.browsed_since:0Np;
    / already a reply where getdata did not defer (before q 3.6); a table where it is stubbed
    $[99h=type r; r; browse_reply[r;lim;since]]}

\d .
