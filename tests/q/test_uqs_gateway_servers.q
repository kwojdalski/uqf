/ test_uqs_gateway_servers.q - which servers TorQ's gateway divides a query by (scripts/processes/uqs_gateway_servers.q).

.qt.qtorq.gwservers.test_a_server_that_has_gone_is_forgotten_when_another_of_its_type_comes:{[t]
    had:@[get;`.gw;{[e] ::}];
    `.gw set `servers`addserverattr!(([serverid:`int$()] handle:`int$(); servertype:`symbol$(); active:`boolean$(); attributes:());
        {[h;ty;att] `.gw.servers upsert (`int$1+count .gw.servers;h;ty;1b;att)});
    system "l scripts/processes/uqs_gateway_servers.q";
    add:.gw.addserverattr; add[5i;`rdb;2026.01.05]; add[6i;`hdb;2026.01.04]; add[7i;`rdb;2026.01.05];
    both:exec handle from .gw.servers;
    update active:0b from `.gw.servers where handle in 5 6i; alone:exec handle from .gw.servers;
    / the count of rows numbers a new one here
    .gw.uqs_addserverattr:{[h;ty;att] `.gw.servers upsert (9i;h;ty;1b;att)}; .gw.addserverattr[8i;`rdb;2026.01.06]; after:exec handle from .gw.servers;
    $[had~(::); ![`.;();0b;enlist `gw]; `.gw set had];
    .qunit.assertEquals[both;5 6 7i;"two that are there stay"];
    .qunit.assertEquals[alone;5 6 7i;"one that has gone stays while no other comes: TorQ says it is inactive"];
    .qunit.assertEquals[after;6 7 8i;"and goes when one does, its type's alone"]};
