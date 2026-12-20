/ coercion.q - the shared text-to-type layer for external sources (.qetl.coerce).
/ .
/ Implements the question bank (issue #73), answered there: sources return text
/ that q must coerce, and there IS one shared coercion layer rather than a
/ per-source cast. Three trap classes were named as having actually bitten
/ the real sources, and each is handled explicitly below rather than left to
/ q's own casts:
/ .
/   floats      - decimal separators, exponents, and EMPTY-AS-ZERO
/   timestamps  - format, and a date where a timestamp was expected
/   symbols     - trailing whitespace and case
/ .
/ WHY A SHARED LAYER AND NOT A CAST AT EACH SITE
/ .
/ Every one of these traps returns a plausible value rather than an error, so
/ a per-source cast is a per-source opportunity to get it wrong quietly. The
/ requirements' own phrasing - "is there one shared coercion layer" - is the
/ answer: one place, tested once, named in the source contract.
/ .
/ WHAT I MEASURED, INCLUDING WHERE I WAS WRONG
/ .
/ Two things I expected to be traps are NOT, on this KDB-X build, and the
/ comments below say so rather than repeating folklore:
/ .
/   "F"$"" is already 0n, not 0f. So q does not silently turn a missing
/   number into a zero, and the empty-to-null mapping here agrees with q
/   rather than correcting it.
/ .
/   `$"EURUSD " TRIMS: the resulting symbol is 6 characters and matches
/   `EURUSD under both = and ~, and a join on it returns its row. So
/   trailing whitespace on a symbol is not a q-level trap at all. The trim
/   below is kept because it is free and a source may pad in ways `$ does
/   not handle, but it is not fixing a q behaviour.
/ .
/ Three traps ARE real and measured, and they are why this file exists:
/ .
/   "P"$"2026.09.15" silently yields midnight. A date where a timestamp was
/   expected collapses every row in a day onto 00:00, destroying intraday
/   ordering - so every markout at a positive horizon reads the wrong
/   quote. Nothing errors; the numbers are simply wrong. THIS IS THE WORST
/   ONE.
/ .
/   "F"$"1,0842" silently yields 0n. A European decimal comma does not
/   truncate, it DELETES the value - and a null rate then propagates as
/   "no data" rather than as a parse failure anyone would investigate.
/ .
/   `$"eurusd" does not match `EURUSD. Unlike whitespace, case is not
/   folded by `$, so a lower-case source symbol misses every join and
/   returns an empty table that reads as "no data for that pair".

\d .

/ ------------------------------------------------------------------ FLOAT

/ Characters that are legitimately part of a number, once a decimal comma
/ has been normalised. Anything else means the field is not a number at all
/ rather than a number needing cleanup.
.qetl.coerce.numeric_chars:".-+eE0123456789"

/ Coerce text to a float, normalising a European decimal comma.
/ .
/ The comma is the real trap, measured: "F"$"1,0842" is 0n, so the value is
/ not truncated, it is DELETED. A null rate then reads downstream as "no
/ data for this row" rather than as a parse failure someone would
/ investigate - and for an FX rate, quietly having no price is materially
/ different from having a wrong one.
/ .
/ Empty also maps to null, which AGREES with q ("F"$"" is already 0n) rather
/ than correcting it. It is stated explicitly here anyway, because a reader
/ should not have to know that to trust the function, and because a future
/ build changing it would otherwise change this function's meaning silently.
/ .
/ A comma followed by EXACTLY three digits is refused, not guessed: "1,234"
/ is 1234 with a thousands separator as often as it is 1.234 with a decimal
/ comma, and reading it as the latter is 1000x off with nothing erroring.
/ A null is a coercion failure, which is counted and visible. "1,0842" and
/ "1,5" are unambiguous and still read as decimals.
/ .
/ A sign is accepted only at the start or after an exponent: "F"$"--1" is 1,
/ so the character test alone let a doubled sign through as a number.
/ .
/ An infinite result is null too (#3152): "F"$"1e400" is 0w, and an
/ overflowing field passed downstream as a real value.
/ @param str the text to coerce
/ @return the float, or 0n when the text is empty, not numeric, ambiguous, or
/ overflows to an infinity
/ @eg .qetl.coerce.to_float["1.0842"]  ->  1.0842
/ @eg .qetl.coerce.to_float["1,0842"]  ->  1.0842
/ @eg .qetl.coerce.to_float["1,234"]   ->  0n
/ @eg .qetl.coerce.to_float[""]        ->  0n
/ @eg .qetl.coerce.to_float["1e400"]   ->  0n
.qetl.coerce.to_float:{[str]
    trimmed:trim str;
    if[0=count trimmed; :0n];
    / a decimal comma, only when there is no dot - "1,234.56" is a thousands
    / separator and this layer deliberately does NOT guess at those
    if[any trimmed=","; if[any trimmed="."; :0n]];
    / the digits after the comma, up to an exponent or the end: "1,234e5" is as ambiguous as "1,234" (#3499)
    if[1=sum trimmed=","; after:(1+first where trimmed=",")_trimmed; if[3=first (where not after in .Q.n),count after; :0n]];
    normalised:$[any trimmed=","; ssr[trimmed;",";"."]; trimmed];
    if[not all normalised in .qetl.coerce.numeric_chars; :0n];
    if[not .qetl.coerce.signs_placed normalised; :0n];
    v:"F"$normalised;
    / "F"$ on garbage also gives 0n, so this is belt-and-braces rather than
    / the primary check - but it costs nothing and covers a form the
    / character test admits, e.g. "1.2.3".
    $[0w=abs v; 0n; v]}

/ Is every sign in this numeric text at the start, or right after an
/ exponent? "--1", "1-2" and "+-3" are not numbers, though every character is.
/ @eg .qetl.coerce.signs_placed each ("-1";"1e-5";"--1";"1-2")  ->  1100b
/ (),s: one character is a char ATOM in q - "5" - and `where` of an atom is 'type.
.qetl.coerce.signs_placed:{[s] s:(),s; i:where s in "+-"; all (i=0) or (s i-1) in "eE"}

/ Coerce text to a long, mapping empty to null rather than zero.
/ .
/ An infinite result is null too (#3152): "J"$"9223372036854775807" is 0W,
/ which is the overflow of a field, not a value.
/ @param str the text to coerce
/ @return the long, or 0Nj when the text is empty, not numeric, or infinite
/ @eg .qetl.coerce.to_long["42"]                   ->  42
/ @eg .qetl.coerce.to_long["9223372036854775807"]  ->  0N
.qetl.coerce.to_long:{[str]
    trimmed:trim str;
    if[0=count trimmed; :0Nj];
    if[not all trimmed in .qetl.coerce.numeric_chars; :0Nj];
    if[not .qetl.coerce.signs_placed trimmed; :0Nj];
    j:"J"$trimmed;
    $[0W=abs j; 0Nj; j]}

/ ------------------------------------------------------------- TIMESTAMP

/ Coerce text to a timestamp, accepting both ISO and q spellings.
/ .
/ A source emitting "2026-09-15T09:30:00" is not malformed; q's own "P"$
/ handles several forms, but the DATE-ONLY case is the trap. "2026-09-15"
/ coerces happily to 2026.09.15D00:00:00.000000000 - so every row in a day
/ collapses onto midnight, every intraday ordering is destroyed, and every
/ markout at a positive horizon reads from the wrong quote. Nothing errors;
/ the numbers are simply wrong.
/ .
/ So a date-only value is REFUSED here rather than widened. A caller that
/ genuinely wants midnight can say so with `to_date_as_midnight`, which is
/ explicit and greppable.
/ .
/ A ZONE SUFFIX - Z, or an offset +hh:mm / -hh:mm (+hhmm, +hh) - is applied,
/ so the result is UTC. "P"$ alone reads the clock and ignores "+02:00",
/ placing the row two hours off with nothing erroring, and the separator
/ rewrite below turned the "-" of "-05:00" into a null. A suffix that is
/ there but unreadable is a null, not a guess.
/ .
/ A SLASHED date is refused: "05/09/2026" is 5 September or 9 May, q reads it
/ as the latter, and "15/09/2026" as null - so which day a source meant would
/ depend on the day of the month. Like "1,234" in to_float, ambiguous is null.
/ .
/ So is anything that does not START WITH ITS YEAR (#2868): "P"$ reads a
/ day-first dashed "05-02-2026" as 2 May and "25-02-2026" as null - the same
/ trap - and digit-only text (epoch milliseconds, a compact 20260915103000) as
/ a timestamp decades away, never null. The text must open with a four-digit
/ year and a "-" or "." and carry a T, D or space before its clock.
/ @return the timestamp in UTC, or 0Np when empty, malformed, date-only,
/ slashed, digit-only or not year-first
/ @eg .qetl.coerce.to_timestamp["2026-09-15T09:30:00"]  ->  2026.09.15D09:30:00
/ @eg .qetl.coerce.to_timestamp["2026-09-15T11:30:00+02:00"]  ->  2026.09.15D09:30:00
/ @eg .qetl.coerce.to_timestamp["2026-09-15"]           ->  0Np
.qetl.coerce.to_timestamp:{[str]
    trimmed:trim str;
    if[0=count trimmed; :0Np];
    if[.qetl.coerce.is_date_only[trimmed]; :0Np];
    if[any trimmed="/"; :0Np];
    zoned:.qetl.coerce.utc_offset[trimmed];
    if[null last zoned; :0Np];
    / The date-only test above ran with the zone suffix still on, so "2026-09-15Z"
    / passed it. Run it again on the text the suffix was stripped from, and refuse
    / a T/D/space with no digit after it: that is a date, not a clock.
    local:.qetl.coerce.iso_clock trim first zoned;
    if[0=count local; :0Np];
    if[.qetl.coerce.is_date_only[local]; :0Np];
    if[not .qetl.coerce.has_clock local; :0Np];
    if[not .qetl.coerce.is_year_first local; :0Np];
    / Written out in full before "P"$ reads it (#3262): PeachQ's "P"$ reads an
    / abbreviated form ("T09:30", "2026-9-5T...") as null where KDB-X reads it.
    normalised:.qetl.coerce.canonical local;
    if[0=count normalised; :0Np];
    parsed:"P"$normalised;
    if[not .qetl.coerce.clock_in_range normalised; :0Np];
    / PeachQ's "P"$ reads q's whole range: an offset past either end would wrap to the other, and the last instant reads as 0Wp
    p:"j"$parsed; o:"j"$last zoned;
    $[$[o>0; p>o-0W; o<0; p<0W+o; not 0W=abs p]; parsed - last zoned; 0Np]}

/ A date's text as q's YYYY.MM.DD: a four-digit year, then a one- or two-digit
/ month and day, all split by the same "-" or ".".
/ @param str the date text
/ @return "YYYY.MM.DD", or "" when it is not that shape
/ @eg .qetl.coerce.date_text each ("2026-9-5";"2026.09.15";"2026-09")  ->  ("2026.09.05";"2026.09.15";"")
/ @private
.qetl.coerce.date_text:{[str]
    if[5>count str; :""];
    p:(str 4) vs str;
    if[not 3=count p; :""];
    if[not (4=count p 0) and all (count each 1_p) in 1 2; :""];
    if[not all (raze p) in .Q.n; :""];
    "." sv (p 0;-2#"0",p 1;-2#"0",p 2)}

/ Timestamp text written out in full, as every interpreter's "P"$ reads it: YYYY.MM.DDDhh:mm:ss[.fffffffff].
/ .
/ The clock is ISO's: hh, hh:mm or hh:mm:ss (or hhmm, hhmmss), two digits to a
/ field, a fraction only after the seconds. The fields left out are zeros; a
/ fraction past nanoseconds is cut, as "P"$ cuts it. Anything else - one-digit
/ hours, an empty field, a fourth field, a fraction of an hour or a minute
/ (which KDB-X read as a fraction of a second) - is not a clock.
/ @param str timestamp text, zone suffix stripped, with a T, D or space before its clock
/ @return the full text, or "" when it is not a date and a clock
/ @eg .qetl.coerce.canonical each ("2026-09-15T09:30";"2026-9-5 0930";"2026-09-15T09.5")  ->  ("2026.09.15D09:30:00";"2026.09.05D09:30:00";"")
/ @private
.qetl.coerce.canonical:{[str]
    at:first where str in "TD ";
    if[null at; :""];
    date:.qetl.coerce.date_text at#str;
    if[0=count date; :""];
    clock:(at+1)_str;
    fi:clock?".";
    main:fi#clock;
    frac:(fi+1)_clock;
    f:$[":" in main; ":" vs main; (count main) in 2 4 6; 2 cut main; ()];
    if[not (count f) within 1 3; :""];
    if[not all 2=count each f; :""];
    if[not all (raze f) in .Q.n; :""];
    point:fi<count clock;
    if[point and (3>count f) or 0=count frac; :""];
    if[not all frac in .Q.n; :""];
    date,"D",(":" sv 3#f,("00";"00")),$[point; ".",9#frac,9#"0"; ""]}

/ The clock of timestamp text checked character by character, with an ISO
/ decimal comma read as the point it means (#3195). "P"$ stops at the first
/ character it does not expect and keeps what it read, so "09:30:00 EST" was
/ 09:30 UTC - the zone NAME silently dropped - and "09:30:00,5" lost its half
/ second. A clock is digits, colons and at most one decimal sign; anything
/ else after the T, D or space - a zone name, a word - refuses the text.
/ @param str timestamp text, zone suffix already stripped and trimmed
/ @return the text with a decimal comma made a point, or "" when its clock
/ holds anything else
/ @eg .qetl.coerce.iso_clock each ("2026-09-15T09:30:00,5";"2026-09-15T09:30:00 EST")  ->  ("2026-09-15T09:30:00.5";"")
/ @private
.qetl.coerce.iso_clock:{[str]
    at:first where str in "TD ";
    if[null at; :str];
    clock:(at+1)_str;
    if[not all clock in .Q.n,":.,"; :""];
    if[1<sum clock in ".,"; :""];
    ((at+1)#str),ssr[clock;",";"."]}

/ Does this timestamp text open with a four-digit year and a "-" or ".", and
/ carry a T, D or space before its clock? Epoch digits and a day- or
/ month-first date do not, and "P"$ misreads both rather than refusing them.
/ @param str timestamp text, zone suffix already stripped
/ @return 1b when the text is year-first with a date/time separator
/ @eg .qetl.coerce.is_year_first each ("2026-09-15T09:30:00";"1772029800020";"05-02-2026 14:30:00")  ->  100b
/ @private
.qetl.coerce.is_year_first:{[str]
    if[5>count str; :0b];
    (all (4#str) in .Q.n) and ((str 4) in "-.") and any str in "TD "}

/ Does this text carry a clock, if it has a time separator at all? "2026-09-15T"
/ has the separator and nothing after it, which "P"$ reads as midnight.
/ @param str timestamp text, zone suffix already stripped
/ @return 0b when a T, D or space is followed by no digit; 1b otherwise
/ @eg .qetl.coerce.has_clock each ("2026-09-15T";"2026-09-15T09:30:00";"2026-09-15")  ->  011b
/ @private
.qetl.coerce.has_clock:{[str]
    at:first where str in "TD ";
    $[null at; 1b; any (at+1)_str in .Q.n]}

/ Is the hour of this normalised timestamp text a real one? "P"$ rolls an
/ impossible hour into the next day - "...D25:00:00" reads as 01:00 the day
/ after - where it nulls an impossible minute or second. 24 is accepted only
/ as ISO's end-of-day "24:00:00", never "24:30". Text with no clock reads as
/ in range: whether it parses at all is "P"$'s call.
/ @param str timestamp text with "D" or a space before the clock
/ @return 1b when the hour field is 00-23, or 24 with nothing after it
/ @eg .qetl.coerce.clock_in_range["2026.09.15D25:00:00"]  ->  0b
/ @eg .qetl.coerce.clock_in_range["2026.09.15D24:00:00"]  ->  1b
.qetl.coerce.clock_in_range:{[str]
    at:first where str in "D ";
    if[null at; :1b];
    hour:"J"$2#(at+1)_str;
    if[null hour; :1b];
    $[hour<24; 1b; hour=24; not any (at+4)_str in "123456789"; 0b]}

/ Split a timestamp's zone suffix off: (the text without it; its offset east
/ of UTC as a timespan). No suffix is an offset of 0D; one that is there and
/ unreadable is 0Nn. Only the CLOCK is searched for a sign - the "-"s of an
/ ISO date come before the T, D or space that starts it. Trimmed first, as
/ to_timestamp trims: a leading space was taken for the clock's (#2548).
/ @eg .qetl.coerce.utc_offset["2026-09-15T09:30:00-05:00"]  ->  ("2026-09-15T09:30:00";-0D05:00)
.qetl.coerce.utc_offset:{[str]
    str:trim str;
    if[last[str] in "Zz"; :(-1_str;0D)];
    clock:first where str in "TD ";
    if[null clock; :(str;0D)];
    at:clock+first where (clock _ str) in "+-";
    if[null at; :(str;0D)];
    digits:((at+1)_str) except ":";
    if[not (count[digits] in 2 4) and all digits in .Q.n; :(str;0Nn)];
    hm:"J"$(2#digits;2#2_digits,"00");
    if[(23<hm 0) or 59<hm 1; :(str;0Nn)];
    (at#str; $["-"=str at;-1;1]*((0D01*hm 0)+(0D00:01*hm 1)))}

/ Is this text a date with no time part?
/ .
/ Exported because "did the source give me a date where I asked for a
/ timestamp" is a question worth answering explicitly, and because
/ to_timestamp's refusal is otherwise indistinguishable from a parse
/ failure.
.qetl.coerce.is_date_only:{[str]
    trimmed:trim str;
    if[0=count trimmed; :0b];
    / no time separator at all, and short enough to be just a date
    (not any trimmed in "TD ") and 10>=count trimmed}

/ Widen a date-only value to midnight, DELIBERATELY and visibly.
/ .
/ Separate from to_timestamp so that "this column is a date and midnight is
/ correct for it" is a statement in the source declaration rather than an
/ accident of q's casting rules. If intraday ordering matters for the
/ dataset, this is the wrong function and the source needs a real timestamp.
/ Text with a time part is refused, not truncated: "D"$ of a full timestamp
/ gave 0000.00.00, which is not null, and its cast -0Wp - a minus-infinity
/ timestamp that every null check let through to publish.
/ A slashed date is refused as ambiguous (day-first or month-first), as in to_timestamp.
/ So is one that does not open with a four-digit year and a "-" or "." (#3195):
/ "D"$ reads a dashed "05-02-2026" month-first as 2 May, and "25-02-2026" as null.
/ @eg .qetl.coerce.to_date_as_midnight["2026-09-15"]  ->  2026.09.15D00:00:00.000000000
/ @eg .qetl.coerce.to_date_as_midnight["2026-09-15T12:00:00"]  ->  0Np
/ @eg .qetl.coerce.to_date_as_midnight["05/09/2026"]  ->  0Np
/ @eg .qetl.coerce.to_date_as_midnight["05-02-2026"]  ->  0Np
.qetl.coerce.to_date_as_midnight:{[str]
    trimmed:trim str;
    if[not .qetl.coerce.is_date_only trimmed; :0Np];
    if[any trimmed="/"; :0Np];
    if[not (5<=count trimmed) and (all (4#trimmed) in .Q.n) and (trimmed 4) in "-."; :0Np];
    / written out in full: PeachQ's "D"$ reads "2026-9-5" as null (#3262)
    txt:.qetl.coerce.date_text trimmed;
    if[0=count txt; :0Np];
    d:"D"$txt;
    if[null d; :0Np];
    p:`timestamp$d;
    $[p in -0W 0Wp; 0Np; p]}

/ ---------------------------------------------------------------- TIMESPAN

/ Coerce text to a timespan, only in a q timespan's own spelling: [days]D[hh[:mm[:ss[.fraction]]]],
/ or hh:mm[:ss[.fraction]] with no days, two digits to each clock field and the hour under 24.
/ .
/ "N"$ reads anything numeric as SOME span (#3195): "3600" as 36 hours, "3600.0" as
/ 1D12:00, "90." as 3D18:00, "1.5" as an hour and half a second, and "0D25:00:00"
/ rolls into 1D01:00. A cap written as seconds became a different cap, and nothing said so.
/ A day count past 106751, or a span past 0W, is refused too: multiplied out it wraps.
/ @param str the text to coerce
/ @return the timespan, or 0Nn when the text is not in that spelling
/ @eg .qetl.coerce.to_timespan "1D06:30"  ->  1D06:30:00.000000000
/ @eg null .qetl.coerce.to_timespan each ("3600";"3600.0";"90.";"0D25:00:00")  ->  1111b
/ @eg null .qetl.coerce.to_timespan each ("106752D";"106751D23:59:59";"99999999999999999999D01:00")  ->  111b
.qetl.coerce.to_timespan:{[str]
    s:trim (),str;
    hasd:"D" in s;
    days:$[hasd; (s?"D")#s; ""];
    clock:$[hasd; (1+s?"D")_s; s];
    if[hasd and not (0<count days) and all days in .Q.n; :0Nn];
    / a day count past the longest span (106751D) wraps negative when multiplied out
    dn:$[hasd and 18>=count days; "J"$days; 0];
    if[hasd and ((18<count days) or null[dn] or dn>106751); :0Nn];
    if[0=count clock; :$[hasd; `timespan$86400000000000*dn; 0Nn]];
    frac:$["." in clock; (1+clock?".")_clock; ""];
    if["." in clock; clock:(clock?".")#clock];
    hms:":" vs clock;
    / digits alone are a day count's hours only after a D: "12" is not a span, "0D12" is
    if[not (count hms) within (2-hasd;3); :0Nn];
    if[("." in s) and 3>count hms; :0Nn];
    if[not all {(2=count x) and all x in .Q.n} each hms; :0Nn];
    if[("." in s) and not (0<count frac) and all frac in .Q.n; :0Nn];
    if[not all ("J"$hms)<count[hms]#24 60 60; :0Nn];
    / built from its fields rather than by "N"$, which reads "1D" and "0D12" as null on PeachQ
    rest:(sum (count[hms]#3600000000000 60000000000 1000000000)*"J"$hms)+"J"$9#frac,9#"0";
    if[rest>=0W-(86400000000000*dn); :0Nn];
    `timespan$(86400000000000*dn)+rest}

/ ---------------------------------------------------------------- SYMBOL

/ Coerce text to a symbol, trimming and upper-casing.
/ .
/ CASE is the real trap: `$"eurusd" does not match `EURUSD, and in q that is
/ not an error - every join returns zero rows and the result is an empty
/ table that reads as "no data for that pair" rather than as a data bug.
/ This library's convention is upper-case six-letter pairs throughout, and
/ .qf.px.normalize_ccy_pair names the same trap for user input.
/ .
/ The TRIM is defensive rather than corrective, and it is worth being honest
/ about which: measured on this build, `$"EURUSD " already yields a 6-
/ character symbol that matches `EURUSD and joins correctly, so q handles
/ trailing whitespace itself. The trim stays because it costs nothing and a
/ source may pad with characters `$ does not strip, but it is not fixing a
/ q behaviour and should not be cited as doing so.
/ @eg .qetl.coerce.to_symbol["EURUSD "]  ->  `EURUSD
/ @eg .qetl.coerce.to_symbol[" eurusd"]  ->  `EURUSD
.qetl.coerce.to_symbol:{[str]
    trimmed:trim str;
    if[0=count trimmed; :` ];
    `$upper trimmed}

/ Coerce text to a symbol WITHOUT case folding, for identifiers where case
/ is meaningful - an exchange order id, say. Still trims, because trailing
/ whitespace is never meaningful and always silent.
.qetl.coerce.to_symbol_cased:{[str]
    trimmed:trim str;
    if[0=count trimmed; :` ];
    `$trimmed}

/ A source's side text as the library's long: buy is 1, sell is -1 (#3088). Case is folded;
/ anything else - a null, a typo, a vocabulary of the source's own - is refused by name rather
/ than defaulted, because a side defaulted to a buy flips a position without an error.
/ @param who the caller, for the message
/ @param col the sides as symbols or as strings (a column ODBC hands back)
/ @return the sides as longs, 1 or -1
/ @throws error naming who and every spelling that is neither buy nor sell
/ @eg .qetl.coerce.to_side[`demo;`buy`SELL`buy]  ->  1 -1 1
/ @eg .qetl.coerce.to_side[`demo;("buy";"sell")]  ->  1 -1
.qetl.coerce.to_side:{[who;col]
    s:lower $[11h=type col; col; `$col];
    if[count bad:distinct s where not s in `buy`sell;
        '(string who),": side must be buy or sell, not ",", " sv string bad];
    (`buy`sell!1 -1) s}

/ A numeric id as the text of its digits, for an id column that is a string (#3010): the
/ digits, or the empty string - the null id - for a null. A fill id or request id never
/ repeats, so it is a string and not a symbol. Always a char VECTOR, so a column of them
/ is a list of strings even when every id is one digit.
/ @param id a long id, or null
/ @return the id as a string
/ @eg .qetl.coerce.id_text 7  ->  enlist "7"
/ @eg .qetl.coerce.id_text 0N  ->  ""
.qetl.coerce.id_text:{[id] $[null id; ""; string id]}

/ --------------------------------------------------------------- REQUIRE

/ Refuse a null where a value is mandatory.
/ .
/ The coercions above map bad input to null rather than throwing, so a single
/ bad row does not abort a whole window. But some columns cannot be null and
/ still mean anything - a trade with no rate, a row with no timestamp - and
/ for those, publishing the null is worse than failing the window: it puts a
/ hole in the data that every downstream consumer must then remember to
/ check for.
/ @param field the column name, for the message
/ @param v the coerced value
/ @throws error when v is null
.qetl.coerce.require_present:{[field;v]
    if[null v;
        '"require_present: ",string[field]," coerced to null - the source text was empty or malformed, and this column cannot be null"];
    v}

/ Coerce a whole column and report how many values failed.
/ .
/ Returns the count rather than throwing, so a caller can decide: a handful
/ of bad rows in a million might be tolerable and worth logging, while a
/ column that failed entirely means the format changed and the window should
/ not be published at all. That judgement belongs to the worker, not here.
/ @param f one of the to_* functions
/ @param col a list of text values
/ @return dict of values and the failure count
/ `"j"$` because `sum` of a boolean vector is an INT, and 2i does not match
/ 2j under ~ - which is what assertEquals uses. The failure then reads like a
/ miscount rather than a type mismatch. Second time this exact trap has bitten
/ in this session, after .qt.fixture.etl.call_count; it needs types to detect
/ statically, so it stays a reviewer-attention item rather than a checker rule.
.qetl.coerce.coerce_column:{[f;col]
    vals:f each col;
    `values`failed!(vals;"j"$sum null vals)}

\d .
