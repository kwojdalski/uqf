/ worker_dependencies.q - the processes a bounded worker reaches (.qetl.job.bounded.runtime).
/ Split from worker_runtime.q to keep that file under the 800-line budget
/ (#1867); loaded straight after it. Same namespace, unchanged.
/ .
/ It held a dependency registry (declare_dependencies) and two init guards
/ (require_dependencies, require_upstream) that no live path called; #3432
/ removed them rather than leave a contract the docs said ran and nothing did.
/ What stays is the one read of TorQ's server table src/ needs.

\d .

/ The name TorQ gives the process a handle reaches, for a query's log line
/ (.qetl.query.target_of): the one place src/ reads `.servers` for it.
/ @param h an open handle
/ @return the process name, or `remote when the server table does not know it
/ @eg .qetl.job.bounded.runtime.procname_of 0i  ->  `remote
.qetl.job.bounded.runtime.procname_of:{[h]
    n:@[{[hd] exec first procname from .servers.SERVERS where w=hd};h;{[e] `}];
    $[null n; `remote; n]}

\d .
