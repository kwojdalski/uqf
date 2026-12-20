/ live_schema.q - can this tickerplant change a table's shape live, and what does it know of the table?
/ .
/ Asked of an attached stack's tickerplant by `uqs table apply --experimental --attachment`. Read-only.
/ `change` is true only when the plant defined the change function, which it does only with
/ UQF_EXPERIMENTAL_LIVE_SCHEMA=1 and this tree's overlay; an unmodified TorQ tickerplant answers
/ false. `survey` is the plant's own `.qtorq.schema.survey` of the table (live columns and types,
/ the seconds to its next day roll, the live subscribers and whether each is registered as taking a
/ schema notice), null when it has none. `subscribers` repeats the survey's list.
/ .
/ @param req JSON {"table": "quote"}
/ @return JSON {"change": true|false, "survey": {...}|null, "subscribers": [{"handle", "who", "capable"}]}
{[req]
 r:.j.k $[10h=type req;req;string req];
 ok:@[{`add_column_declared in key `.qtorq.schema};`;{0b}];
 s:$[ok;@[{.qtorq.schema.survey x};`$r`table;{0b}];0b];
 .j.j `change`survey`subscribers!(ok;$[99h=type s;s;(::)];$[99h=type s;s`subscribers;()])}
