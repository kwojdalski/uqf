/ live_schema_memory.q - what one process holds of a table, and how much room it has. Read-only.
/ .
/ Asked of each consumer of an attached stack: rows of the table (-1 when it holds none), the heap in
/ use, the machine's physical memory, the process's -w limit (0: none), and its process type.
/ .
/ @param req JSON {"table": "quote"}
/ @return JSON {"rows", "used", "mphy", "wmax", "proctype"}
{[req]
 r:.j.k $[10h=type req;req;string req];
 t:`$r`table;
 w:.Q.w[];
 .j.j `rows`used`mphy`wmax`proctype!($[t in tables[];count value t;-1];w`used;w`mphy;w`wmax;string @[value;`.proc.proctype;`unknown])}
