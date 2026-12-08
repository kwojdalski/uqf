/ process_name.q - this process's TorQ name (.qetl.run.proc_name, #619).
/ .
/ Its own file, loaded first, so that the files that name the process - log.q, lock_wait.q, status.q, run.q,
/ uptime.q - depend on it and not on run.q: log.q reading it out of run.q put log.q, and every file that logs,
/ in one dependency cycle with the run ledger (#3166 ARCH-2). The name stays in .qetl.run, where its callers
/ have always found it.

\d .

/ This process's TorQ name, or the null symbol outside TorQ.
/ .
/ THE ONE READ OF TorQ's PROCESS IDENTITY in src/ (#619). A run record, an
/ uptime session, the status file's instance and the one-worker-per-process
/ claim all name the process, and each used to read .proc.procname itself.
/ TorQ stays the authority - this only reads it - and the fallback is decided
/ here once: outside TorQ there is no name, so the null symbol. What a caller
/ does with a null is its own policy (the status file falls back to the
/ worker's name; the claim is skipped). check.py etl-layering refuses a
/ .proc. reference anywhere else in src/.
/ .
/ Read through a protected eval because .proc is TorQ's and this file is unit
/ tested outside a TorQ process, where .proc does not exist at all. An
/ unwrapped read would make every test here depend on a running stack - the
/ same wrapping .qetl.job.bounded.runtime does for .servers.SERVERS.
/ @return TorQ's .proc.procname, or ` outside TorQ
/ @eg .qetl.run.proc_name[]  ->  ` (plain q)
.qetl.run.proc_name:{[] @[value;`.proc.procname;`]}
