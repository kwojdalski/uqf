/ live_schema.q - can this tickerplant change a table's shape live, and who is subscribed to it?
/ .
/ Asked of an attached stack's tickerplant by `uqs table apply --experimental` when the attachment
/ opted in. Read-only. `change` is true only when the plant defined the change function, which it
/ does only with UQF_EXPERIMENTAL_LIVE_SCHEMA=1 and this tree's overlay; an unmodified TorQ
/ tickerplant answers false. `subscribers` are the table's live subscribers and whether each is
/ registered as taking a schema notice.
/ .
/ @param req JSON {"table": "quote"}
/ @return JSON {"change": true|false, "subscribers": [{"handle", "who", "capable"}]}
{[req]
 r:.j.k $[10h=type req;req;string req];
 ok:@[{`.qtorq.schema.add_column_declared in key `.qtorq.schema};`;{0b}];
 s:$[ok;@[{.qtorq.schema.survey x};`$r`table;{0b}];0b];
 .j.j `change`subscribers!(ok;$[99h=type s;s`subscribers;()])}
