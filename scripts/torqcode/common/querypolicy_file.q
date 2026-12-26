/ querypolicy_file.q - read scripts/torqconfig/dataaccess/querypolicy.csv, or refuse it whole.
/ .
/ The one reader of that file: the gateway holds getdata requests to it (gateway/querypolicy.q),
/ and the chained tickerplant opens tables to outside subscribers by it (handlers/subscribers.q).
/ torq.q loads KDBSERVCODE/common/ before both, in every process.

\d .checkinputs

/ The operations a policy row can allow.
policyoperations:`raw`aggregate

/ Private: "a|b" as `a`b, and "" as an empty list rather than one null.
policylist:{[s] {x where not null x}`$"|"vs s}

/ Private: a timespan cell as one: any form "N" parses (0D01:00:00, 1D, 01:00:00, 0D01:00). A bare number is
/ refused (null): "N" reads it as hours on KDB-X and as null on PeachQ, so it has no one meaning.
policyspan:{[s] $[s like "*[D:]*"; "N"$s; 0Nn]}

/ The policies in a policy file, keyed by table and role, refusing a file
/ that would quietly allow more than it says.
/ @param path the file, as a file symbol
/ @return tablename,role-keyed table: maxrange, requiredfilters, operations, functions, maxrows, maxbytes, timeout, basis
/ @eg .checkinputs.readquerypolicy `:scripts/torqconfig/dataaccess/querypolicy.csv
readquerypolicy:{[path]
    t:("SS****JJ**";enlist",")0:path;
    / A blank line reads as an all-null row, which would refuse the file (#2592).
    t:select from t where not null tablename;
    / Qualified: inside qSQL a bare name resolves at the root, not in this
    / namespace, so `policylist` alone was 'policylist at load.
    t:update maxrange:.checkinputs.policyspan each maxrange, timeout:.checkinputs.policyspan each timeout,
        requiredfilters:.checkinputs.policylist each requiredfilters,
        operations:.checkinputs.policylist each operations,
        functions:.checkinputs.policylist each functions from t;
    bad:{[t;c;f] exec tablename from t where not f each t c};
    if[count b:bad[t;`operations;{(count x)&all x in .checkinputs.policyoperations}];
        '"querypolicy: ",(", "sv string b)," - operations must be one or more of ","|"sv string policyoperations];
    if[count b:bad[t;`maxrange;{x>0}],bad[t;`maxrows;{x>0}],bad[t;`maxbytes;{x>0}],bad[t;`timeout;{x>0}];
        '"querypolicy: ",(", "sv string distinct b)," - maxrange, maxrows, maxbytes and timeout must all be set and positive"];
    if[count d:exec tablename from select from t where 1<(count;i) fby ([]tablename;role);
        '"querypolicy: ",(", "sv string distinct d)," - one row per table and role"];
    `tablename`role xkey t}

\d .
