/ ledger_leave.q - an attachment that depended on a table another attachment
/ created stops depending on it.
/ .
/ Removes the attachment from the `users` of the table's ownership record, so
/ the creator's detach is no longer held back by it. Changes nothing else. The name stays
/ while an attachment of the same name, under a token not in "tokens" (another machine's), has
/ joined, or was put there by a +uses block a restart read - unless "uses" says that block is
/ this attachment's.
/ .
/ @param req JSON {"table", "attachment", "tokens": [...], "uses"?}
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
 jo:$[`joined in key rec;(),rec`joined;()] except (nm," "),/:r`tokens;
 rec[`joined]:jo;
 same:$[count jo;any (nm," ")~/:(1+count nm)#'jo;0b];
 / the names a restart read from +uses blocks, by table: in this record only when a restart made it
 us:@[value;`.uqfattach.uses;()!()];
 read:$[(t in key us) and `created in key rec;$["persisted"~rec`created;any nm~/:(),us t;0b];0b];
 if[read and `uses in key r;.uqfattach.uses[t]:(us t) except enlist nm;read:0b];
 same:same or read;
 if[not same;rec[`users]:rec[`users] except enlist nm];
 .uqfattach.owned[t]:.j.j rec;
 .j.j `status`users!("left";rec`users)}
