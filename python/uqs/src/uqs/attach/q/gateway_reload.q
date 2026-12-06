/ gateway_reload.q - tell one gateway an HDB reload is starting or has ended, as a
/ native end of day does (#3315).
/ .
/ Sent over IPC as one lambda by uqs.attach.hdb_where to each gateway discovery
/ lists: "reloadstart" before the HDB readers reload, "reloadend" after. These are
/ TorQ's own (gateway.q): reloadstart holds queries for the reload, and reloadend
/ releases them and re-reads every server's attributes - the dates and tables the
/ gateway routes by - so a date or table a write added becomes routable. TorQ's
/ wdb.q informgateway sends the same two messages.
/ .
/ @param req JSON {"message": "reloadstart"|"reloadend"}
/ @return JSON string: status "done", "failed" or "refused", and the error
{[req]
 m:`$(.j.k $[10h=type req;req;string req])`message;
 if[not m in `reloadstart`reloadend;:.j.j `status`detail!("refused";"not a reload message: ",string m)];
 if[not m in key `.;:.j.j `status`detail!("failed";"not a TorQ gateway: it defines no ",string m)];
 r:@[{[m] (value m)[`]; ""};m;{[e] e}];
 .j.j `status`detail!($[0=count r;"done";"failed"];r)}
