/ test_attached_outcome.q - what an attached run reports and exits with (.qdev.attached.outcome, scripts/jobs/attached_lib.q).

system "l scripts/jobs/attached_lib.q";

.qt.qdev.attached.outcome.beforeNamespace_keep:{[] .qt.qdev.attached.outcome.was:.qdev.attached.reload_state;}
.qt.qdev.attached.outcome.afterNamespace_restore:{[] `.qdev.attached.reload_state set .qt.qdev.attached.outcome.was;}

/ outcome and exit code of `result`, with the readers reloaded or not.
.qt.qdev.attached.outcome.of:{[dirty;result;dry;forced]
    @[`.qdev.attached.reload_state;`dirty;:;dirty];
    r:.qdev.attached.outcome[result;dry;forced];
    .qunit.assertEquals[r`queryable;`queryable=r`outcome;"queryable is that outcome and no other"];
    (r`outcome;"j"$r`code)}

/ A run whose plan was cut short said queryable, exit 0, for a range `job backfill --wait` exits 1 for (#3317); an idle one
/ whose day is not on disk said it too.
.qt.qdev.attached.outcome.test_a_short_or_lost_range_is_never_queryable:{[t]
    of:.qt.qdev.attached.outcome.of;
    short:`state`uncovered!(`completed;"its plan stopped"); lost:`state`lost!(`idle;"holds no row");
    .qunit.assertEquals[of[0b;enlist[`state]!enlist `completed;0b;0b];(`queryable;0);"the whole range, on disk"];
    .qunit.assertEquals[of[0b;short;0b;0b];(`incomplete;1);"the end of the range is not covered"];
    .qunit.assertEquals[of[1b;short;0b;0b];(`incomplete;1);"whatever the readers did"];
    .qunit.assertEquals[of[0b;short;1b;0b];(`incomplete;1);"a rehearsal of it too"];
    .qunit.assertEquals[of[0b;lost;0b;0b];(`not_in_hdb;1);"covered, and not in the HDB"];
    .qunit.assertEquals[of[1b;lost;0b;0b];(`written_not_queryable;3);"a reader that refused the date has named it already"];
    .qunit.assertEquals[of[1b;enlist[`state]!enlist `idle;0b;0b];(`written_not_queryable;3);"a reader has not reloaded"];
    .qunit.assertEquals[of[0b;enlist[`state]!enlist `stopped;0b;0b];(`stopped;4);"an operator's stop keeps its own code"]};

/ Only a run that ended well is asked whether its days are on disk: a failed one has its own error to give.
.qt.qdev.attached.outcome.test_a_finished_run_is_told_of_its_lost_days:{[t]
    was:.qetl.job.bounded.lost.why; root:`:/no/such/hdb;
    `.qetl.job.bounded.lost.why set {[root;worker] $[worker=`whole; ""; "holds no row for 1 date"]};
    got:.[{[root] .qdev.attached.with_lost[;root;]'[([] state:`idle`completed`failed`idle);`w`w`w`whole]};enlist root;{[e] e}];
    `.qetl.job.bounded.lost.why set was;
    .qunit.assertEquals[`lost in/: key each got;1100b;"idle and completed, not failed, nor one whose days are all there"];
    .qunit.assertEquals[got[0]`lost;"holds no row for 1 date";"in the words of the check"]};
