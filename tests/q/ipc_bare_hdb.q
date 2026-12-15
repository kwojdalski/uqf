/ ipc_bare_hdb.q - a child q standing in for an HDB that has loaded none of this tree (test_ipc_self_contained.q, #3593):
/ a table, and one overlay function the real HDB does load (.qetl.mapped.tob_at), stubbed.
trades:([] sym:`a`b`c`a; px:1 2 3 4f)
.qetl.mapped.tob_at:{[a] a*2}
