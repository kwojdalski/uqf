/ live_schema_apply.q - add columns to a table of the attached tickerplant, live. WRITES.
/ .
/ Calls `.qtorq.schema.add_column_declared[table;names;types;declared;deadline]` on the plant,
/ which does the whole change in one step (flush, marker in the log, widen, notify every subscriber
/ that takes a notice) and refuses to start after the deadline. The plant authorizes the caller
/ itself: only the admin path may call it. Defined only with the live schema switch on.
/ .
/ @param req JSON {"table", "names": [...], "types": "s", "declared": [...], "deadline": "2026.12.20D14:05:06.250000000"}
/   - deadline "" for none
/ @return JSON {"outcomes": [{"handle", "who", "capable", "outcome"}, ...]}, one row per subscriber
{[req]
 r:.j.k $[10h=type req;req;string req];
 res:.qtorq.schema.add_column_declared[`$r`table;`$(),r`names;(),r`types;`$(),r`declared;"P"$r`deadline];
 .j.j (enlist `outcomes)!enlist res}
