/ live_schema_notices.q - how each subscriber answered the latest live schema change of a table. Read-only.
/ .
/ The plant's own record (`.qtorq.schema.notices`): "sent" until the subscriber acknowledges the
/ notice, then "acked" or "failed" with the reason. The apply asks it after the change, because a
/ subscriber that failed its notice has fallen back to the old shape and the change's own answer
/ cannot say so. Defined only on a plant with the live schema switch on.
/ .
/ @param req JSON {"table": "quote"}
/ @return JSON {"notices": [{"handle", "who", "state", "detail"}, ...]} for the latest version
{[req]
 r:.j.k $[10h=type req;req;string req];
 t:`$r`table;
 n:select handle,who,state,detail from .qtorq.schema.notices where table=t, version=max version;
 .j.j (enlist `notices)!enlist n}
