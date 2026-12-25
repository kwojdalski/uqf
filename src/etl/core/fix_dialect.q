/ fix_dialect.q - what a FIX ExecutionReport means (.qetl.fix.dialect, #3091): the
/ declared map from tags to columns, and the decoder that plugs it into the
/ Kafka ingest as a wire format (core/kafka_topics.q's `.qetl.kafka.decoders`).
/ .
/ A DIALECT IS DATA. One venue spells the parent order's id in tag 583, another
/ in 9000; one reports a trade as ExecType 1, another as F. That is a different
/ declaration, not different code:
/ .
/   tags         column -> its tag, for the columns of the plant's order_events
/   parent_tag   the tag the parent order's id travels in (a configured tag: FIX
/                has none that every venue uses). It becomes the parent_id column
/   msg_type     the MsgType (35) the dialect reads; an ExecutionReport is "8"
/   required     the columns whose tag a message must carry; absent, it is refused
/   exec_types, statuses, sides   the text of tag 150, 39 and 54 -> the symbol
/                or +1/-1 the plant holds
/ .
/ THE DECODER reads a message through fix.q's checks, then only the tags the
/ dialect maps: a tag the message did not carry is a null or empty cell, never a
/ default; a value that is not what its column holds (an unknown ExecType, a
/ number that is not one, a timestamp that is not a UTCTimestamp) is refused,
/ not coerced. A message refused by the decoder is COUNTED
/ (.qetl.fix.counts) and LOGGED once, with its refusal's name, and the error is
/ re-raised so the ingest dead-letters the record and the feed goes on.
/ .
/ THE REFUSALS fix.q lists, and: not_execution_report (35 is not the dialect's),
/ missing_required (a required tag is absent or empty) and bad_value.

\d .

/ dialect name -> its declaration, each stored enlisted (the registry idiom).
.qetl.fix.dialects:(`symbol$())!()

/ How many messages each dialect's decoder has accepted, and refused by name since the process started.
/ Keys are `accepted and each refusal's name; a test or a monitor reads it.
.qetl.fix.counts:(`symbol$())!`long$()

/ The keys a dialect declaration takes.
.qetl.fix.dialect.keys:`tags`parent_tag`msg_type`required`exec_types`statuses`sides

/ Which dialect key holds the value map of each column that has one.
.qetl.fix.dialect.mapped:`exec_type`ord_status`side!`exec_types`statuses`sides

/ Declare a FIX dialect and register it as a Kafka wire format of the same name.
/ @param name the dialect's name, a symbol; also the `format` a topic names
/ @param decl dict of tags (column -> tag), parent_tag, msg_type, required, exec_types, statuses and sides
/ @return the name
/ @throws error naming a missing or unknown key, a tag that is not a positive long, a header or trailer tag, two columns on one tag, a required column with no tag, or a name another wire format already has
/ @eg .qetl.fix.dialect.define[`fix;.qetl.fix.dialect.get `fix]
.qetl.fix.dialect.define:{[name;decl]
    if[not -11h=type name; '"define: a FIX dialect is named by a symbol"];
    who:"define: FIX dialect ",string name;
    / A dialect named json replaced the JSON decoder of every topic that reads it (#3262).
    if[(name in key .qetl.kafka.decoders) and not name in key .qetl.fix.dialects;
        'who," would replace the ",string[name]," wire format's decoder - name the dialect something else"];
    if[not 99h=type decl; 'who,"'s declaration must be a dictionary"];
    .qetl.declared.refuse_unknown[who;"a FIX dialect";decl;.qetl.fix.dialect.keys];
    if[count miss:.qetl.fix.dialect.keys except key decl; 'who," is missing ",", " sv string miss];
    if[not (99h=type decl`tags) and 7h=type value decl`tags; 'who,"'s tags must map each column to a long tag"];
    if[not (-7h=type decl`parent_tag) and 0<decl`parent_tag; 'who,"'s parent_tag must be a positive long"];
    if[not 10h=type decl`msg_type; 'who,"'s msg_type must be a string"];
    d:decl;
    d[`tags]:(decl`tags),(enlist `parent_id)!enlist decl`parent_tag;
    if[0>=min value d`tags; 'who,"'s tags must be positive"];
    / Two columns on one tag would read the same text into both (#3195): a parent_tag
    / of 11 made parent_id a copy of cl_ord_id, with nothing refused.
    / Nor may a column read a header or trailer tag (#3389): parent_tag 10 decoded the
    / checksum into parent_id, and encode then wrote a second 10= the decoder refuses.
    if[count framing:where (d`tags) in 8 9 10 35;
        'who," maps ",(", " sv string framing)," to a FIX header or trailer tag (8, 9, 10, 35) - use a body tag"];
    g:group d`tags;
    if[count shared:where 1<count each g;
        'who," maps ",(", " sv string g first shared)," to tag ",(string first shared)," - each column needs its own tag"];
    if[count lost:(decl`required) except key d`tags; 'who," requires ",(", " sv string lost),", which have no tag"];
    .qetl.fix.dialects[name]:enlist d;
    .qetl.kafka.decoders[name]:.qetl.fix.decode[name];
    name}

/ The declaration of a dialect.
/ @param name the dialect
/ @return its declaration dict
/ @throws error naming the dialect and the known ones
/ @eg (.qetl.fix.dialect.get `fix)`msg_type  ->  enlist "8"
.qetl.fix.dialect.get:{[name]
    if[not name in key .qetl.fix.dialects;
        '"fix: dialect ",string[name]," is not declared - declared: ",", " sv string key .qetl.fix.dialects];
    first .qetl.fix.dialects name}

/ Private: the empty cell of a column type.
/ @private
.qetl.fix.nulls:"psjfC"!(0Np;`;0N;0n;"")

/ Private: a refusal of a value, naming the tag.
/ @private
.qetl.fix.bad_value:{[tag;raw;why] '.qetl.fix.refusal[`bad_value;"tag ",string[tag],"=",(.qetl.fix.shown raw)," ",why]}

/ A FIX UTCTimestamp (YYYYMMDD-HH:MM:SS, with .sss to .sssssssss) as a timestamp.
/ @param tag the tag it came from, for the refusal
/ @param raw the text
/ @return a timestamp
/ @throws bad_value when it is not a UTCTimestamp
/ An hour of 24 or more is refused (#3195): "N"$"25:00:00" is a day and an hour,
/ which rolled the row into the next day with nothing refused. Every character is
/ checked (#3262): KDB-X's "N"$ took any separator between the minutes and seconds.
/ @eg .qetl.fix.timestamp[60;"20261001-10:00:00.123"]  ->  2026.10.01D10:00:00.123000000
.qetl.fix.timestamp:{[tag;raw]
    n:count raw;
    ok:(n in 17 21 24 27) and ("-"=raw 8) and (all (8#raw) in .Q.n) and (all ":"=raw 11 14) and all raw[9 10 12 13 15 16] in .Q.n;
    ok:ok and $[n>17; ("."=raw 17) and all (18_raw) in .Q.n; 1b];
    d:$[ok; "D"$8#raw; 0Nd];
    t:$[ok; "N"$9_raw; 0Nn];
    if[(null d) or (null t) or not t within 0D,0D23:59:59.999999999;
        .qetl.fix.bad_value[tag;raw;"is not a UTCTimestamp (YYYYMMDD-HH:MM:SS[.fff])"]];
    (`timestamp$d)+t}

/ Is this text a FIX Int (an optional "-", then digits) or, with a point allowed,
/ a FIX Float? "J"$ and "F"$ read "--5" as 5, "+-3" as -3 and "0x10" as 16 (#3195);
/ FIX has no "+", no exponent and no hex, so none of them is a number on the wire.
/ @param point 1b to allow one decimal point (a Float), 0b for an Int
/ @param raw the text
/ @return 1b when it is one
/ @eg .qetl.fix.is_number[1b;] each ("-1.5";"--5";"0x10";"5.")  ->  1001b
/ @private
.qetl.fix.is_number:{[point;raw]
    s:$["-"=first raw; 1_raw; raw];
    digits:s except ".";
    (0<count digits) and (all digits in .Q.n) and $[point; 1>=sum s="."; not "." in s]}

/ Private: one column's cell, from its tag's text. A symbol or a code that is blank, or that a NUL would cut short, is
/ refused in a required column and null in any other: a field nobody requires does not cost the fill.
/ @private
.qetl.fix.value:{[spec;col;t;tag;raw]
    if[0=count raw; :.qetl.fix.nulls t];
    if[(t="s") or col in key .qetl.fix.dialect.mapped;
        k:`$raw;
        / a symbol ends at a NUL: "EUR\000USD" would be `EUR, silently. Those after the text are only padding.
        short:"\000" in (0|1+last where not raw in " \000")#raw;
        if[short or null k;
            if[col in spec`required; .qetl.fix.bad_value[tag;raw;$[short; "holds a NUL character"; "is blank"]]];
            :.qetl.fix.nulls t];
        if[not col in key .qetl.fix.dialect.mapped; :k];
        m:spec .qetl.fix.dialect.mapped col;
        if[not k in key m; .qetl.fix.bad_value[tag;raw;"is not one of ",", " sv string key m]];
        :m k];
    if[t="C"; :raw];
    if[t="p"; :.qetl.fix.timestamp[tag;raw]];
    if[t="j"; v:$[.qetl.fix.is_number[0b;raw]; "J"$raw; 0Nj]; if[(null v) or 0W=abs v; .qetl.fix.bad_value[tag;raw;"is not a whole number"]]; :v];
    if[t="f"; v:$[.qetl.fix.is_number[1b;raw]; "F"$raw; 0n]; if[(null v) or 0w=abs v; .qetl.fix.bad_value[tag;raw;"is not a finite number"]]; :v];
    '"fix: column ",string[col]," has the type ",(string t)," which a FIX field cannot be read as"}

/ The text of a tag in a parsed message, empty when absent.
/ @private
.qetl.fix.text:{[d;tag] $[tag in key d; d tag; ""]}

/ Read one ExecutionReport as the cells of the columns asked for.
/ @param name the dialect
/ @param schema dict column -> its type character (p s j f or C), in the cells' order
/ @param msg the message text
/ @return the cells, in the schema's order
/ @throws a refusal naming what is wrong (fix.q's, not_execution_report, missing_required or bad_value), or an error naming a column the dialect maps no tag for
/ @eg first .qetl.fix.row[`fix;(enlist `sym)!enlist "s";.qetl.fix.encode[`fix;"|";`source_time`sym`order_id`cl_ord_id`exec_id`exec_type`ord_status`side!(2026.10.09D10:00:00;`BTC;"V1";"C1";"E1";`new;`new;1j)]]  ->  `BTC
.qetl.fix.row:{[name;schema;msg]
    spec:.qetl.fix.dialect.get name;
    tags:spec`tags;
    wanted:key schema;
    if[count lost:wanted except key tags; '"fix: dialect ",string[name]," maps no tag for column(s) ",", " sv string lost];
    d:.qetl.fix.parse msg;
    if[not (spec`msg_type)~.qetl.fix.text[d;35];
        '.qetl.fix.refusal[`not_execution_report;"MsgType (35) is ",.qetl.fix.text[d;35]," - this dialect reads ",spec`msg_type]];
    if[count gone:(spec`required) where 0=count each .qetl.fix.text[d;] each tags spec`required;
        '.qetl.fix.refusal[`missing_required;"no value for ",", " sv {string[y]," (",string[x],")"}'[tags gone;gone]]];
    .qetl.fix.value[spec]'[wanted;value schema;tags wanted;.qetl.fix.text[d;] each tags wanted]}

/ Private: count a decoder outcome by name.
/ @private
.qetl.fix.tally:{[outcome] .qetl.fix.counts[outcome]:1+0^.qetl.fix.counts outcome;}

/ Decode one record's payload for the Kafka ingest: the cells of the schema, or a refusal that is counted and logged.
/ .
/ The refusal is raised again after it is counted, so the ingest dead-letters the record with the
/ refusal's text as its detail; nothing here decides what happens to a refused record.
/ @param name the dialect
/ @param schema dict column -> type character
/ @param payload the record's payload, a FIX message
/ @return the cells in the schema's order
/ @throws the refusal
/ @eg .qetl.fix.decode[`fix;(enlist `sym)!enlist "s";.qetl.fix.encode[`fix;"|";`source_time`sym`order_id`cl_ord_id`exec_id`exec_type`ord_status`side!(2026.10.09D10:00:00;`BTC;"V1";"C1";"E1";`new;`new;1j)]]  ->  enlist `BTC
.qetl.fix.decode:{[name;schema;payload]
    r:.[{[n;s;p] (1b;.qetl.fix.row[n;s;p])};(name;schema;payload);{(0b;x)}];
    if[not first r;
        err:last r;
        why:.qetl.fix.refusal_name err;
        .qetl.fix.tally why;
        .qetl.log.ch.warn[`source;"fix message refused";`dialect`reason`detail!(name;why;(160&count err)#err)];
        'err];
    .qetl.fix.tally `accepted;
    last r}


/ Private: the digits n with the decimal point k places from the right, trailing zeros dropped.
/ @private
.qetl.fix.place:{[n;k]
    s:string n;
    if[k<=0; :s,(neg k)#"0"];
    s:((0|1+k-count s)#"0"),s;
    r:(neg[k]_s),".",(neg k)#s;
    r:(1+last where not r="0")#r;
    $["."=last r; -1_r; r]}

/ Private: a float's text (q's, which may carry an exponent) as positional digits.
/ @private
.qetl.fix.positional:{[s]
    m:s; ex:0;
    if["e" in s; i:s?"e"; ex:"J"$(i+1)_s except "+"; m:i#s];
    dm:$["." in m; (count m)-1+m?"."; 0];
    .qetl.fix.place["J"$m except ".";dm-ex]}

/ Private: a number as FIX writes it - no exponent, no trailing zeros, and exact.
/ .
/ The fewest significant digits (15 to 17) whose text reads back as the very same
/ float (#3262): ten decimals wrote 4e-11 as 0 and cut a small price's digits,
/ and .Q.f fell back to an exponent past 9e5, which FIX cannot carry. The digits
/ are q's own at each \P (restored after), which every interpreter agrees on; a
/ number whose text would pass 64 characters (beyond about 1e-46 or 1e64) is
/ refused: KDB-X's "F"$ cannot read back a text of about 100.
/ @private
.qetl.fix.number:{[x]
    if[0w=abs x; '"fix: ",(string x)," is not a finite number"];
    if[0f=x; :"0"];
    a:abs x;
    old:system "P";
    s:@[{[a] {[a;p] system "P ",string p; string a}[a] each 15 16 17};a;{[old;e] system "P ",string old; 'e}[old]];
    system "P ",string old;
    t:.qetl.fix.positional each s;
    t:t where 64>=count each t;
    t:t where 0f=a-"F"$t;
    if[0=count t; '"fix: ",(string x)," cannot be written as a FIX Float"];
    $[x<0; "-"; ""],first t}

/ Private: whether a cell is null, or an empty string.
/ @private
.qetl.fix.empty:{[v] $[10h=type v; 0=count v; null v]}

/ Private: the text of one cell, the inverse of .qetl.fix.value. A value the
/ column's map does not hold is refused (#3195): it was written as an empty tag.
/ @private
.qetl.fix.render:{[spec;col;v]
    if[col in key .qetl.fix.dialect.mapped;
        m:spec .qetl.fix.dialect.mapped col;
        if[not v in value m; '"fix: ",string[col]," ",(.Q.s1 v)," is not one of ",", " sv .Q.s1 each distinct value m];
        :string first key[m] where value[m]=v];
    / an infinity is written as text decode cannot read back, and differently by each interpreter
    if[-12h=type v; if[v in (-0Wp;0Wp); '"fix: ",string[col]," ",(.Q.s1 v)," is not a finite timestamp"]];
    if[(type v) in -5 -6 -7h; if[v in (neg;::)@\:(-5 -6 -7h!(0Wh;0Wi;0W)) type v; '"fix: ",string[col]," ",(.Q.s1 v)," is not a finite integer"]];
    if[-12h=type v; :(ssr[string `date$v;".";""]),"-",string `time$v];
    if[-9h=type v; :.qetl.fix.number v];
    / a real is written by its own shortest text, read back as the float it names
    if[-8h=type v; :.qetl.fix.number $[0w=abs v; "f"$v; "F"$string v]];
    if[(type v) in -5 -6 -7h; :string v];
    if[-11h=type v; :string v];
    v}

/ Write an ExecutionReport as a FIX message: the inverse of row.
/ .
/ A cell that is null or empty is left out - the message carries only what is known, as a venue's does -
/ so decoding it gives the same null back. Timestamps are written to the millisecond.
/ @param name the dialect
/ @param sep the separator, SOH or a pipe
/ @param row dict of column -> value, any of the dialect's columns
/ @return the message
/ @throws error naming a column the dialect maps no tag for, a value holding the separator or SOH, or a float that is not finite
/ @eg .qetl.fix.encode[`fix;"|";`sym`side!(`BTC;1j)]  ->  "8=FIX.4.4|9=17|35=8|55=BTC|54=1|10=055|"
.qetl.fix.encode:{[name;sep;row]
    spec:.qetl.fix.dialect.get name;
    tags:spec`tags;
    if[count lost:(key row) except key tags; '"fix: dialect ",string[name]," maps no tag for column(s) ",", " sv string lost];
    known:where not .qetl.fix.empty each value row;
    cs:(key row) known;
    vals:.qetl.fix.render[spec]'[cs;value[row] known];
    / a value holding the separator (or SOH) would end its field early: undecodable (#3262)
    if[count bad:where {[sep;v] any v in sep,.qetl.fix.soh}[sep] each vals;
        '"fix: ",(", " sv string cs bad)," holds the separator or SOH - the message could not be read back"];
    (.qetl.fix.build[sep;"FIX.4.4";35j,tags cs;(enlist spec`msg_type),vals])}

/ The default dialect: FIX 4.4 ExecutionReports, with the parent order's id in tag 583 (ClOrdLinkID).
/ A venue that puts it elsewhere declares its own dialect over this one.
/ Every FIX 4.4 ExecType and OrdStatus is decoded, plus the 4.2 ExecTypes 1 and 2 (partial fill, fill): a report a venue
/ may legally send is never dead-lettered for its type. ExecType H (trade_cancel) busts a fill and G (trade_correct) corrects one.
.qetl.fix.dialect.default:.qetl.fix.dialect.define[`fix;`tags`parent_tag`msg_type`required`exec_types`statuses`sides!(
    `source_time`sending_time`venue`sym`order_id`cl_ord_id`orig_cl_ord_id`exec_id`exec_type`ord_status`side`order_qty`price`last_qty`last_px`cum_qty`leaves_qty`avg_px`fee`fee_ccy`text!
        60 52 207 55 37 11 41 17 150 39 54 38 44 32 31 14 151 6 12 479 58;
    583;
    enlist "8";
    `source_time`sym`order_id`cl_ord_id`exec_id`exec_type`ord_status`side;
    (`$'"0123456789ABCDEFGHI")!`new`partial_fill`fill`done_for_day`canceled`replaced`pending_cancel`stopped`rejected`suspended`pending_new`calculated`expired`restated`pending_replace`trade`trade_correct`trade_cancel`order_status;
    (`$'"0123456789ABCDE")!`new`partially_filled`filled`done_for_day`canceled`replaced`pending_cancel`stopped`rejected`suspended`pending_new`calculated`expired`accepted_for_bidding`pending_replace;
    (`$'"12")!1 -1j)]

\d .
