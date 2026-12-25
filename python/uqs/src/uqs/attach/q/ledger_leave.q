/ ledger_leave.q - an attachment that depended on a table another attachment
/ created stops depending on it.
/ .
/ Removes the attachment from the `users` of the table's ownership record, so
/ the creator's detach is no longer held back by it. Changes nothing else. The name stays
/ while an attachment of the same name, under another token (another machine's), has joined.
/ .
/ @param req JSON {"table", "attachment", "token"}
/ @return JSON {"status": "left"|"absent", "users": [...]}
{[req]
 r:.j.k $[10h=type req;req;string req];
 t:`$r`table;
 own:@[value;`.uqfattach.owned;()!()];
 own:$[count own;(key own)!.j.k each value own;()!()];
 if[not t in key own;:.j.j `status`users!("absent";())];
 rec:own t;
 if[not `users in key rec;:.j.j `status`users!("left";())];
 nm:r`attachment;
 jo:$[`joined in key rec;(),rec`joined;()] except enlist nm," ",r`token;
 rec[`joined]:jo;
 same:$[count jo;any (nm," ")~/:(1+count nm)#'jo;0b];
 if[not same;rec[`users]:rec[`users] except enlist nm];
 .uqfattach.owned[t]:.j.j rec;
 .j.j `status`users!("left";rec`users)}
