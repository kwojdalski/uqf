/ live_schema_check.q - would the plant refuse this change, and why? Read-only.
/ .
/ Asks `.qtorq.schema.check` of the attached tickerplant: keyed table, Kafka envelope, a type clash,
/ declaration order. Defined only on a plant with the live schema switch on.
/ .
/ @param req JSON {"table": "quote", "names": ["venue"], "types": "s", "declared": ["time", ..., "venue"]}
/ @return JSON {"why": ""} - empty when the plant would take it
{[req]
 r:.j.k $[10h=type req;req;string req];
 why:.qtorq.schema.check[`$r`table;`$(),r`names;(),r`types;`$(),r`declared];
 .j.j (enlist `why)!enlist why}
