/ fix.q - the FIX tag=value wire format (.qetl.fix, #3091): parse a message, check
/ it, and build one. Pure functions: no state, no I/O, no logging (the counting
/ and the log line are fix_dialect.q's, which is what an ingest calls).
/ .
/ WHY HERE AND NOT IN .qf.*. The quant library is domain maths over market
/ data: prices, fills, benchmarks. A wire format is an INGEST concern - what a
/ feed's bytes mean before they are rows - and it sits beside the decoders it
/ plugs into (core/kafka_topics.q), which the library must not know about.
/ .
/ A message is `tag=value` fields, each ended by SOH (0x01) or, as logs and
/ tests write it, a pipe. Whichever of the two the message carries is its
/ separator: a message with an SOH is never read as pipe-separated, so a pipe
/ in a Text (58) value survives. A repeating group is NOT supported: a tag that
/ appears twice is refused (duplicate_tag) rather than guessed at, which no
/ ExecutionReport this tree reads needs.
/ .
/ THE CHECKS, in the order a receiver makes them. BeginString (8) first,
/ BodyLength (9) second, CheckSum (10) last; BodyLength is the byte count from
/ after 9's separator to the separator before 10, inclusive; CheckSum is the
/ byte sum of everything up to and including that separator, modulo 256, as
/ three digits. A message failing any of them is refused BY NAME, and nothing is
/ ever made up for it: no tag is defaulted, repaired or skipped.
/ .
/ THE REFUSALS (the text after "fix: ", up to the next colon):
/   not_text         the message is not a string
/   empty_message    nothing to parse
/   malformed_field  a field with no `=`, an empty tag or a tag that is not a number,
/                    or a message whose last field is not ended by its separator
/   duplicate_tag    a tag twice
/   missing_tag      8, 9 or 10 is not where it belongs, or 35 is absent
/   bad_body_length  9 is not the message's byte count
/   bad_checksum     10 is not the byte sum, or not three digits
/ fix_dialect.q adds not_execution_report, missing_required and bad_value.

\d .

/ The SOH byte FIX separates its fields with.
.qetl.fix.soh:"c"$1

/ The text of a refusal: it names the refusal, then says what was wrong.
/ @param name the refusal's name
/ @param detail what was wrong, in a sentence
/ @return the error text
/ @eg .qetl.fix.refusal[`bad_checksum;"10=001 but the bytes sum to 045"]  ->  "fix: bad_checksum: 10=001 but the bytes sum to 045"
.qetl.fix.refusal:{[name;detail] "fix: ",string[name],": ",detail}

/ The names a refusal can have: this file's, and fix_dialect.q's.
.qetl.fix.refusals:`not_text`empty_message`malformed_field`duplicate_tag`missing_tag`bad_body_length`bad_checksum`not_execution_report`missing_required`bad_value

/ The refusal's name in an error text, or `other for an error that is not a refusal.
/ .
/ Only a listed refusal's name counts (#3262): an error that merely starts with
/ "fix: " - a dialect mapping no tag for a column, say - is a programming error,
/ not a refusal named by its first sentence.
/ @param err an error text
/ @return a symbol
/ @eg .qetl.fix.refusal_name each ("fix: bad_checksum: 10=001";"fix: dialect fix maps no tag for column(s) x")  ->  `bad_checksum`other
.qetl.fix.refusal_name:{[err]
    if[not (10h=type err) and "fix: "~5#err; :`other];
    n:`$first ":" vs 5_err;
    $[n in .qetl.fix.refusals; n; `other]}

/ The separator a message uses: SOH when it holds one, else a pipe.
/ @param msg the message
/ @return a character
/ @eg .qetl.fix.separator "8=FIX.4.4|9=5|"  ->  "|"
.qetl.fix.separator:{[msg] $[.qetl.fix.soh in msg; .qetl.fix.soh; "|"]}

/ The bytes a checksum is taken over: the message with a pipe separator read as the SOH it stands for.
/ .
/ A pipe-separated message is a real one with its SOH bytes swapped for a pipe so it can be read, pasted and
/ written in a test, and its CheckSum is the real message's. So the checksum counts each separator as SOH
/ whichever form the message is in; a pipe-form message and its SOH form agree.
/ @param msg the message
/ @param sep its separator
/ @return the message with every separator an SOH
/ @eg .qetl.fix.wire["8=A|9=1|";"|"]  ->  "8=A\0019=1\001"
.qetl.fix.wire:{[msg;sep] ?[msg=sep;.qetl.fix.soh;msg]}

/ The FIX checksum of bytes: their sum modulo 256.
/ @param msg the text the checksum covers
/ @return a long, 0 to 255
/ @eg .qetl.fix.checksum "A"  ->  65
.qetl.fix.checksum:{[msg] (sum "j"$msg) mod 256}

/ Private: the three-digit text of a checksum.
/ @private
.qetl.fix.three:{[n] -3#"000",string n}

/ Build a message: BeginString and BodyLength in front, CheckSum behind, the fields between.
/ @param sep the separator, SOH or a pipe
/ @param begin the BeginString value, e.g. "FIX.4.4"
/ @param tags the body's tags in order, 35 first
/ @param vals each tag's value, a string
/ @return the message, every field ended by the separator
/ @eg .qetl.fix.build["|";"FIX.4.4";enlist 35j;enlist "8"]  ->  "8=FIX.4.4|9=5|35=8|10=171|"
.qetl.fix.build:{[sep;begin;tags;vals]
    / parse reads SOH or a pipe only: a message on any other separator could not be read back
    if[not (-10h=type sep) and sep in .qetl.fix.soh,"|";
        '"fix: the separator must be SOH or \"|\", not ",.Q.s1 sep];
    body:raze {[sep;t;v] string[t],"=",v,sep}[sep]'[tags;vals];
    pre:("8=",begin,sep,"9=",string[count body],sep),body;
    pre,"10=",.qetl.fix.three[.qetl.fix.checksum .qetl.fix.wire[pre;sep]],sep}

/ Private: the first forty characters of a field, for a refusal's text. A NUL is shown as "?": KDB-X ends an error's text at one.
/ @private
.qetl.fix.shown:{[part] s:(40&count part)#part; @[s;where s="\000";:;"?"]}

/ Private: whether a tag's or BodyLength's text is plain digits with no leading zero.
/ @param s the text
/ @return a boolean
/ @eg .qetl.fix.digits each ("55";"055";"+54";"0")  ->  1001b
/ @private
.qetl.fix.digits:{[s] (0<count s) and (all s in "0123456789") and (1=count s) or not "0"=first s}

/ Private: the fields of a message split at the separator, each into a tag and its text.
/ @private
.qetl.fix.fields:{[msg;sep]
    body:$[sep=last msg; -1_msg; msg];
    parts:sep vs body;
    if[any 0=count each parts;
        '.qetl.fix.refusal[`malformed_field;"an empty field - two separators in a row, or a leading one"]];
    eq:parts?\:"=";
    bad:(eq=count each parts) or eq=0;
    if[any bad; '.qetl.fix.refusal[`malformed_field;"no tag=value in \"",.qetl.fix.shown[parts first where bad],"\""]];
    / a tag is plain digits with no leading zero: "J"$ would read 055 and +54 too (#3195)
    tags:"J"$eq#'parts;
    tags[where not .qetl.fix.digits each eq#'parts]:0N;
    if[any null tags; '.qetl.fix.refusal[`malformed_field;"the tag of \"",.qetl.fix.shown[parts first where null tags],"\" is not a number - digits only, no sign or leading zero"]];
    if[count[tags]<>count distinct tags;
        '.qetl.fix.refusal[`duplicate_tag;"tag ",string[first where 1<count each group tags]," appears more than once - repeating groups are not read"]];
    `tags`vals`parts`body!(tags;(eq+1)_'parts;parts;body)}

/ Private: refuse a message whose last field is not CheckSum (10), or whose
/ CheckSum is not ended by the separator (#3195) - a message cut right after its
/ checksum's digits is not known to be whole.
/ @private
.qetl.fix.trailer:{[tags;msg;sep]
    if[not 10=last tags; '.qetl.fix.refusal[`missing_tag;"CheckSum (10) must be the last field"]];
    if[not sep=last msg; '.qetl.fix.refusal[`malformed_field;"the message does not end with its separator - every field, CheckSum (10) too, is ended by one"]];
    }

/ Parse and check a FIX message.
/ @param msg the message, SOH or pipe separated
/ @return a dict of tag (long) to its text, 8, 9 and 10 included
/ @throws a refusal naming what is wrong: not_text, empty_message, malformed_field, duplicate_tag, missing_tag, bad_body_length or bad_checksum
/ @eg .qetl.fix.parse[.qetl.fix.build["|";"FIX.4.4";35 55j;("8";"BTC")]] 55
.qetl.fix.parse:{[msg]
    if[4h=type msg; msg:"c"$msg];
    if[not 10h=type msg; '.qetl.fix.refusal[`not_text;"a FIX message is a string"]];
    if[0=count msg; '.qetl.fix.refusal[`empty_message;"nothing to parse"]];
    sep:.qetl.fix.separator msg;
    f:.qetl.fix.fields[msg;sep];
    tags:f`tags;
    parts:f`parts;
    if[not 8=first tags; '.qetl.fix.refusal[`missing_tag;"BeginString (8) must be the first field"]];
    if[not (2<=count tags) and 9=tags 1; '.qetl.fix.refusal[`missing_tag;"BodyLength (9) must be the second field"]];
    .qetl.fix.trailer[tags;msg;sep];
    if[not 35 in tags; '.qetl.fix.refusal[`missing_tag;"MsgType (35) is absent"]];
    d:tags!f`vals;
    start:(count[parts 0]+1)+count[parts 1]+1;
    stop:count[f`body]-count last parts;
    given:$[.qetl.fix.digits d 9; "J"$d 9; 0N];
    if[(null given) or not given=stop-start;
        '.qetl.fix.refusal[`bad_body_length;"9=",d[9]," but the body holds ",string[stop-start]," bytes"]];
    cs:d 10;
    if[not (3=count cs) and all cs in "0123456789";
        '.qetl.fix.refusal[`bad_checksum;"10=",cs," is not three digits"]];
    got:.qetl.fix.checksum .qetl.fix.wire[stop#msg;sep];
    if[not got=`long$"J"$cs;
        '.qetl.fix.refusal[`bad_checksum;"10=",cs," but the bytes sum to ",.qetl.fix.three got]];
    d}

\d .
