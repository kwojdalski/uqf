/ render.q - a value as q text, without the console-width cut (.qf.util).
/ .
/ .Q.s1 and -3! stop at the console width (\c: 80 columns by default, 200
/ under TorQ) and end the text with "..". Anything that RECORDS a rendering
/ - a data-quality failure's detail, a run fact - is then cut before the
/ values that explain it: a crossed book's detail is 391 characters, and
/ what survived was its column names (#605).
/ .
/ In foundation so the library (dqchecks) and the ETL (the workers' quality
/ checks) share one. src/etl/core/log.q renders its fields through it, and
/ loads this file itself when the library is not there (torq_tap.q, the replay script).

\d .

/ A value as q text, IN FULL: a string escaped with no length limit, anything
/ else with the console widened to its 2000-column maximum for the one call,
/ put back even if rendering throws. What is longer than even 2000 columns is
/ rendered in pieces that each fit (uncut), so nothing ends in ".." (#3196).
/ .
/ FLOATS ARE SPELT HERE, NOT BY THE SESSION (#3565). At q's default \P 7,
/ 1.23456789 and 1.23456781 both read 1.234568 (#2623), and a secondary thread
/ (peach) refuses \P, so setting it per call left the text at 7 digits there.
/ A float is now written by float_text from its own digits, so the text is the
/ same in every thread whatever \P is, and reads back as the same float: the
/ fewest of 15, 16 or 17 significant digits that do. 15 first, so 1.2631 stays
/ 1.2631 where \P 17 spells 1.2630999999999999. A value holding no float is
/ left to .Q.s1.
/ @param v any value
/ @return its q literal, as .Q.s1 spells it
/ @eg count .qf.util.full 300#"a"  ->  302
.qf.util.full:{[v]
    if[10h=type v; :.qf.util.quoted[v]];
    c:@[system;"c";{[e] ()}];
    if[2<>count c; :@[.qf.util.exact[0];v;{[e] "'",e}]];
    @[system;"c ",string[c 0]," 2000";::];
    w:last @[system;"c";{[e] 0 0}];
    r:@[.qf.util.exact[w];v;{[e] "'",e}];
    @[system;"c "," " sv string c;::];
    r}

/ Private: does a value hold a float anywhere a rendering would show one.
/ @param v any value
/ @return a boolean
/ @private
.qf.util.floaty:{[v]
    ty:type v;
    $[ty in -9 9 -8 8h; 1b; ty=0h; any .qf.util.floaty each v;
      ty=99h; (.qf.util.floaty key v) or .qf.util.floaty value v;
      ty=98h; .qf.util.floaty flip v; 0b]}

/ Private: `v` as q text under a console `w` columns wide (0 for none), its floats
/ spelt by float_text and the rest by .Q.s1 (uncut, when there is a console).
/ @param w the console width, or 0
/ @param v any value
/ @return its q text, whole
/ @private
.qf.util.exact:{[w;v]
    ty:type v;
    if[not .qf.util.floaty v; :$[w>0; .qf.util.uncut[w;v]; .Q.s1 v]];
    if[ty=-9h; :.qf.util.float_atom v];
    if[ty=9h; :.qf.util.float_list v];
    if[ty=-8h; :.qf.util.real_atom v];
    if[ty=8h; :.qf.util.real_list v];
    / a part is spelt by `piece`: .Q.s1's ",x" for a one-item vector does not read back inside a list, a dictionary or a table
    if[ty=0h; :$[1=count v; "enlist ",.qf.util.piece[w;first v]; "(",(";" sv .qf.util.piece[w] each v),")"]];
    if[ty=99h; :"(",.qf.util.piece[w;key v],")!(",.qf.util.piece[w;value v],")"];
    "flip ",.qf.util.exact[w;flip v]}

/ Private: exact, a one-item vector spelt as enlist of its item, which reads back where the comma does not.
/ @private
.qf.util.piece:{[w;v] $[(1=count v) and (type v) within 1 19h; "enlist ",.qf.util.exact[w;first v]; .qf.util.exact[w;v]]}

/ Private: a float atom as q spells it, with the f of an integral one.
/ @private
.qf.util.float_atom:{[x]
    t:.qf.util.float_text x;
    $[all t in "-0123456789"; t,"f"; t]}

/ Private: a float vector as q spells it: a one-item list with its comma, the f only when every item is integral.
/ @private
.qf.util.float_list:{[v]
    / (),: float_text spells zero as the char atom "0", which sv refuses beside strings
    ts:{(),.qf.util.float_text x} each v;
    / "enlist 1.5", not ",1.5": a one-item vector spelt with the comma does not read back inside a list
    $[1=count v; "enlist ",.qf.util.float_atom first v;
      0=count v; "`float$()";
      (" " sv ts),$[all all each ts in\:"-0123456789"; "f"; ""]]}

/ Private: a real as text that reads back as the same real: the fewest of 6 to 9 significant digits that do, with no e suffix;
/ null and infinities as 0n, 0w, -0w.
/ @private
.qf.util.real_text:{[x]
    if[null x; :"0n"];
    if[(abs x)=0w; :$[x>0; "0w"; "-0w"]];
    if[0x00000000~0x0 vs abs x; :$[0x80=first 0x0 vs x; "-0"; "0"]];
    a:abs`float$x;
    e:`long$floor 10 xlog a;
    / the shortest digit count whose decimal parses (as a real) to the very bits of x
    try:{[x;a;e;p]
        k:e-(p-1);
        n0:`long$a*10 xexp neg k;
        ns:n0+0 1 -1;
        ok:where {[x;c] (0x0 vs "E"$c)~0x0 vs abs x}[x] each (string each ns),\:"e",string k;
        $[count ok; enlist (ns first ok;k); ()]};
    r:();
    p:6;
    while[(0=count r) and p<=9; r:try[x;a;e;p]; p+:1];
    if[0=count r; :string x];
    sg:$[x<0; "-"; ""];
    sg,.qf.util.float_text "F"$(string r[0;0]),"e",string r[0;1]}

/ Private: a real atom as q spells it, with the e that makes it one.
/ @private
.qf.util.real_atom:{[x]
    $[null x; "0Ne"; (),(.qf.util.real_text x),"e"]}

/ Private: a real vector as q spells it: a one-item list as enlist, the e suffix always.
/ @private
.qf.util.real_list:{[v]
    $[1=count v; "enlist ",.qf.util.real_atom first v;
      0=count v; "`real$()";
      (" " sv {(),.qf.util.real_text x} each v),"e"]}

/ Private: a float as text that reads back as the same float, from the fewest of 15, 16 and 17 significant digits that do,
/ laid out as C's %g does at 15 (positional from 1e-4 up to 1e15, else d.ddde+XX). Pure q: no \P, so a secondary thread
/ spells it as the main one does.
/ @param x a float
/ @return text, with no f suffix
/ @eg .qf.util.float_text 1.2631  ->  "1.2631"
.qf.util.float_text:{[x]
    if[null x; :"0n"];
    if[x=0w; :"0w"];
    if[x=-0w; :"-0w"];
    / bitwise: x=0f is tolerant, so every denormal read as zero
    if[0x0000000000000000~0x0 vs abs x; :$[0x80=first 0x0 vs x; "-0"; "0"]];
    a:abs x;
    e:`long$floor 10 xlog a;
    nk:$[a<2.2250738585072014e-308; .qf.util.denormal_digits a; .qf.util.digits[a;e]];
    if[0=count nk; :string x];
    d:string nk 0;
    ex:(nk 1)+(count d)-1;
    d:{$[(1<count x) and "0"=last x; .z.s -1_x; x]} d;
    sg:$[0x80=(0x80 and first 0x0 vs x); "-"; ""];  / the sign bit: x<0 is tolerant too
    sg,$[(ex<-4) or ex>=15;
        (1#d),$[1<count d; ".",1_d; ""],"e",$[ex<0;"-";"+"],{$[2>count x; "0",x; x]} string abs ex;
      ex>=0; $[(count d)<=ex+1; d,(ex+1-count d)#"0"; ((ex+1)#d),".",(ex+1)_d];
      "0.",((((neg ex)-1)#"0"),d)]}

/ Private: the first of 15, 16, 17 significant digits that read back as a, as (digits as a long; power of ten they scale by), () for none.
/ a is scaled in two steps so neither overflows, and the digits tried around the scaled value, since the scaling is off by
/ a unit or so in the last place.
/ @private
.qf.util.digits:{[a;e]
    attempt:{[a;e;p]
        k:e-(p-1);
        h:(neg k) div 2;
        n0:`long$(a*10 xexp h)*10 xexp ((neg k)-h);
        ds:$[p=17; 0,raze {(x;neg x)} each 1+til 40; p=16; 0 1 -1 2 -2; 0 1 -1];
        ns:n0+ds;
        / =, ~, < and > on floats all tolerate a last-place difference (0.1+0.2 = 0.3), so equality is the bytes
        c:"F"$(string each ns),\:"e",string k;
        ok:where {[a;c] (0x0 vs c)~0x0 vs a}[a] each c;
        $[count ok; enlist (ns first ok;k); ()]};
    r:();
    p:15;
    while[(0=count r) and p<=17; r:attempt[a;e;p]; p+:1];
    $[count r; first r; ()]}

/ Private: the shortest digits of a denormal, as digits() gives them. q flushes a denormal to zero in arithmetic (a*1e300 is 0f,
/ 10 xlog a is -0w), so it is read from its bits: a denormal is m*2^-1074 and m*4.94065645841246544 times 1e-324 is its value.
/ @param a a positive denormal float
/ @return (digits as a long; power of ten they scale by), () for none
/ @private
.qf.util.denormal_digits:{[a]
    y:(`long$256 sv `long$0x0 vs a)*4.94065645841246544;
    e0:`long$floor 10 xlog y;
    attempt:{[a;y;e0;p]
        k:(e0-324)-(p-1);
        n0:`long$y*10 xexp ((p-1)-e0);
        ns:n0+0,raze {(x;neg x)} each 1+til 40;
        c:"F"$(string each ns),\:"e",string k;
        ok:where {[a;c] (0x0 vs c)~0x0 vs a}[a] each c;
        $[count ok; (ns first ok;k); ()]};
    r:();
    p:1;
    while[(0=count r) and p<=17; r:attempt[a;y;e0;p]; p+:1];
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
