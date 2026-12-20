/ live_schema_memory.q - what one process holds of a table, and how much room it has. Read-only.
/ .
/ Asked of each consumer of an attached stack: rows of the table (-1 when it holds none), the heap in
/ use, the machine's physical memory, the process's -w limit (0: none), whether it is a wdb that has
/ already saved the table to disk today, and its process type.
/ .
/ @param req JSON {"table": "quote"}
/ @return JSON {"rows", "used", "mphy", "wmax", "saved", "proctype"}
{[req]
 r:.j.k $[10h=type req;req;string req];
 t:`$r`table;
 w:.Q.w[];
 sd:@[value;`.wdb.savedir;`];
 sd:hsym $[10h=type sd;`$sd;sd];
 saved:any {[sd;t;p] not ()~key ` sv sd,p,t}[sd;t] each key sd;
 .j.j `rows`used`mphy`wmax`saved`proctype!($[t in tables[];count value t;-1];w`used;w`mphy;w`wmax;saved;string @[value;`.proc.proctype;`unknown])}
