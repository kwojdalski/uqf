/ render.q - a value as q text, without the console-width cut (.qf.util).
/ .
/ .Q.s1 and -3! stop at the console width (\c: 80 columns by default, 200
/ under TorQ) and end the text with "..". Anything that RECORDS a rendering
/ - a data-quality failure's detail, a run fact - is then cut before the
/ values that explain it: a crossed book's detail is 391 characters, and
/ what survived was its column names (#605).
/ .
/ In foundation so the library (dqchecks) and the ETL (the workers' quality
/ checks) share one. src/etl/core/log.q keeps its own copy (value1, quoted)
/ because processes load it without the library - torq_tap.q and every
/ worked example - and tests/q/test_render.q holds the two to the same
/ output.

\d .

/ A value as q text, IN FULL: a string escaped with no length limit, anything
/ else with the console widened to its 2000-column maximum and floats shown to
/ 15 significant digits (\P 15) for the one call, both put back even if
/ rendering throws. At the default \P 7, 1.23456789 and 1.23456781 both read
/ 1.234568 (#2623). 15, not \P 0's 17: 15 is the most digits every decimal
/ written with that many reads back as, so 1.2631 stays 1.2631, where 17 spell
/ the binary noise - 1.2630999999999999. What is longer than even 2000 columns
/ is rendered in pieces that each fit (uncut), so nothing ends in ".." (#3196).
/ IN A SECONDARY THREAD (peach) q refuses both settings, so the text is still
/ whole (the pieces are cut at the thread's width) but floats come out at the
/ thread's \P - 7 digits on KDB-X, where 1.23456789 reads 1.234568. The value is
/ rendered, not refused, because dqchecks and the run facts call this from
/ wherever they run; a pure formatter that reads no session setting is the
/ open design call (#3154 QUANT-12).
/ @param v any value
/ @return its q literal, as .Q.s1 spells it
/ @eg count .qf.util.full 300#"a"  ->  302
.qf.util.full:{[v]
    if[10h=type v; :.qf.util.quoted[v]];
    c:@[system;"c";{[e] ()}];
    p:@[system;"P";{[e] ()}];
    if[(2<>count c) and 1<>count p; :.Q.s1 v];
    if[2=count c; @[system;"c ",string[c 0]," 2000";::]];
    if[1=count p; @[system;"P 15";::]];
    w:$[2=count c; last @[system;"c";{[e] 0 0}]; 0];
    r:$[w>0; @[.qf.util.uncut[w];v;{[e] "'",e}]; @[.Q.s1;v;{[e] "'",e}]];
    if[2=count c; @[system;"c "," " sv string c;::]];
    if[1=count p; @[system;"P ",string first p;::]];
    r}

/ Private: `v` as .Q.s1 spells it under a console `w` columns wide, without
/ its cut. .Q.s1 stops a longer rendering at w-1 characters ending "..", so
/ such a value is rendered in parts that each fit and joined as q joins
/ them: a simple list as its halves, (a),(b); a general list item by item;
/ a dictionary as its key and value; a table as its column dictionary; a
/ one-item list as its item enlisted; a string escaped, a symbol, and a lambda
/ as its own text, none with any limit (#3196, #3262).
/ @param w the console width .Q.s1 renders at
/ @param v any value
/ @return its q text, whole
/ @private
.qf.util.uncut:{[w;v]
    r:.Q.s1 v;
    if[not (".."~-2#r) and (w-1)<=count r; :r];
    ty:type v;
    if[ty=10h; :.qf.util.quoted v];
    if[ty=100h; :string v];
    / a long symbol, and a one-item list (a one-row table's columns, a one-key
    / dictionary's value) as its item enlisted, were still cut (#3262)
    if[ty=-11h; :"`",string v];
    if[(ty within 0 76h) and 1=count v; :.qf.util.part[w;v]];
    if[(ty within 1 76h) and 1<count v;
        h:(count v) div 2;
        :"(",.qf.util.part[w;h#v],"),(",.qf.util.part[w;h _ v],")"];
    if[(0h=ty) and 1<count v; :"(",(";" sv .qf.util.part[w] each v),")"];
    if[99h=ty; :"(",.qf.util.part[w;key v],")!(",.qf.util.part[w;value v],")"];
    if[98h=ty; :"flip ",.qf.util.uncut[w;flip v]];
    r}

/ Private: a part of a value being rendered whole: a one-item list as "enlist" and
/ its item, since .Q.s1's ",x" does not read back inside a larger text (#3262).
/ @private
.qf.util.part:{[w;v] $[(type[v] within 0 76h) and 1=count v; "enlist ",.qf.util.uncut[w;first v]; .qf.util.uncut[w;v]]}

/ A string as a q string literal: \ " newline, carriage return and tab
/ escaped as q writes them, every other byte outside printable ASCII as a
/ three-digit octal escape - exactly as -3! spells it, without its cut.
/ @param s a string
/ @return the literal
/ @eg .qf.util.quoted "a\nb"  ->  "\"a\\nb\""
.qf.util.quoted:{[s]
    esc:{[ch] i:`int$ch;
        $[ch in "\\\""; "\\",ch;
          ch="\n"; "\\n";
          ch="\r"; "\\r";
          ch="\t"; "\\t";
          (i<32) or i>126; "\\",raze string 8 8 8 vs i;
          enlist ch]};
    / -3! keeps a one-character string's leading "," - without it the
    / literal reads as a char atom (#2626).
    $[1=count s; ",";""],"\"",(raze esc each s),"\""}

\d .
