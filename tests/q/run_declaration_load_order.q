/ run_declaration_load_order.q - the declaration load with every tie broken in REVERSE (#3155). Run as a CHILD process
/ through .qt.support.reverse_declaration_load: q tests/q/run_declaration_load_order.q
/ .
/ Within a directory, src/etl/init.q loads declarations alphabetically, after the peers .qetl.load.after says each needs.
/ A file that reads a peer at load time without being listed there loads only while the alphabet happens to put the peer
/ first - and fails on the day either is renamed. Loading with .qetl.load.reverse set puts it after its peer only when
/ the map says so, so a missing entry fails here, now. Prints RESULT|ok, or RESULT|fail|<the load's error>.

system "l src/init.q";
.qetl.load.reverse:1b;
r:@[{system "l src/etl/init.q"; ""};::;{x}];
-1 "RESULT|",$[count r; "fail|",r; "ok"];
exit 0
