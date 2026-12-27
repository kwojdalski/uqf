/ uqs_gateway_servers.q - the gateway forgets a server that has gone once another of its type is there.
/ .
/ TorQ keeps the row of a closed connection for an hour (.gw.clearinactivetime), with the dates that server held, and getdata takes the
/ FIRST row of each type to divide a query between the tiers. After a restart of rdb1 that was the dead one's: right for the rest of
/ the day, and after the next end of day a query over both tiers went to the RDB for dates it had handed over, and failed.
/ .
/ Loaded by gateway1 after ${KDBCODE}/processes/gateway.q (VENDORED_LOAD_OVERLAY in python/uqs/src/uqs/stack/procs.py).
if[not `uqs_addserverattr in key `.gw;
    .gw.uqs_addserverattr:.gw.addserverattr;
    .gw.addserverattr:{[h;ty;att]
        r:.gw.uqs_addserverattr[h;ty;att];
        delete from `.gw.servers where servertype=ty, not active;
        r}];
