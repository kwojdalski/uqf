/ errors.q - an error text the gateway sends a client is valid UTF-8.
/ .
/ A backend's error comes back through the gateway as "error: failed to run query on server ...: <text>", and the text
/ holds whatever the backend's q signalled, any byte of it. kola, the client of `uqs query`, aborts the whole process
/ on a byte that is not UTF-8 (a Rust panic nothing can catch), so the text is made valid where the gateway sends its
/ reply: .gw.sendclientreply (a backend's error, a join's, a closed connection; not TorQ's own refusal of a server type
/ the caller misspelled, which it sends directly). The query a
/ backend runs is not touched, so what a role may send (.pm, the query policy) is judged on the same text as before.
/ .lg.uqf_utf8 is scripts/torqconfig/settings/default.q's, loaded in every process.
/ .
/ WHEN IT RUNS. TorQ's gateway.q defines .gw.sendclientreply after this file loads, so the wrap is a TorQ init function,
/ run once everything is loaded (.proc.addinitlist, as segmentedtickerplant.q does).

\d .gw

/ Wrap .gw.sendclientreply: an error (status false; true is a result, the caller's data) with a text has it made valid.
uqf_valid_errors:{[x]
    `.gw.sendclientreply set {[f;queryid;result;status] f[queryid;$[(not status) and 10h=type result; .lg.uqf_utf8 result; result];status]}[.gw.sendclientreply];
    (::)}

\d .

.proc.addinitlist (`.gw.uqf_valid_errors;`)
