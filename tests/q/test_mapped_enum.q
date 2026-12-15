/ test_mapped_enum.q - the mapped searches see the same logical values through the local transport and where the HDB is loaded (#3556).
/ .
/ A mapped symbol column is an enumeration. Read from the HDB's files it keeps its enumeration, against ANY domain; an HDB process
/ answering over IPC decodes it. These tests hold the two equal on a real on-disk HDB whose `sym` is enumerated against a padded
/ sym file and whose `source` is enumerated against a second domain, `venue`, in another order - so a column read against the wrong
/ domain is a wrong symbol, not a longer list. A variant has `sym` itself enumerated against a second domain.
/ .
/ "Where the HDB is loaded" is a child process (tests/q/run_mapped_enum.q native): it loads the HDB as an HDB process does and runs
/ the same cases, which is the half of an IPC call that computes the answer. Claims, each held to a value and not to "it ran":
/   * every search gives the same result, and the same meta, locally as where the HDB is loaded, on both HDBs
/   * a probe the domain lacks matches nothing, throws nothing and grows no domain: the sym files are the same BYTES afterwards
/   * a null probe matches nothing, and does not disturb the other probes
/   * a column on a second domain comes back as symbols (type 11h), the ones that were written
/   * past two million rows, a search's heap growth follows its probes, never the column: and the measurement sees a whole-column
/     decode when there is one (the control)

/ The HDBs and the scratch space, built once for the suite.
.qt.qetl.mapped.enum.dirs:()!()

.qt.qetl.mapped.enum.child:{[args] system "env ",.qt.support.q_interpreter[]," tests/q/run_mapped_enum.q ",args," -q < /dev/null 2>&1"}

.qt.qetl.mapped.enum.beforeNamespace_build:{[]
    system "l tests/q/run_mapped_enum.q";
    scratch:first system "mktemp -d";
    ds:(`sym`instr)!(scratch,"/hdb_sym";scratch,"/hdb_instr");
    {[scratch;dom;d] .qt.qetl.mapped.enum.child "build ",d," 20 2 ",string dom}[scratch]'[key ds;value ds];
    .qt.qetl.mapped.enum.dirs:`scratch`sym`instr!(scratch;ds`sym;ds`instr);
    }

.qt.qetl.mapped.enum.afterNamespace_remove:{[]
    if[count s:.qt.qetl.mapped.enum.dirs`scratch; system "rm -rf ",s];
    }

/ The bytes of the domain files of an HDB: what a search must leave alone.
.qt.qetl.mapped.enum.domains:{[d] (`sym`venue`instr) ! {[d;n] read1 hsym `$d,"/",string n}[d] each `sym`venue`instr}

/ Every case, run locally through the HDB's directory (this process's own `sym` is put back by the transport).
.qt.qetl.mapped.enum.local:{[d] .qt.fixture.mapped_enum.local[hsym `$d; .qt.fixture.mapped_enum.cases[]]}

/ Every case run where the HDB is loaded, by a child that loads it.
.qt.qetl.mapped.enum.native:{[d]
    out:d,".native";
    .qt.qetl.mapped.enum.child "native ",d," ",out;
    get hsym `$out}

.qt.qetl.mapped.enum.test_every_search_is_identical_locally_and_where_the_hdb_is_loaded:{[t]
    {[d]
        l:.qt.qetl.mapped.enum.local d;
        n:.qt.qetl.mapped.enum.native d;
        bad:key[l] where not {[l;n;k] (l k)~n k}[l;n] each key l;
        .qunit.assertEquals[bad;`symbol$();"result and meta agree for every case on ",d];
        / and none of them is an error that agrees with itself: an agreed failure is not a result
        failed:key[l] where not first each value l;
        .qunit.assertEquals[failed;`symbol$();"no search threw on ",d]} each .qt.qetl.mapped.enum.dirs`sym`instr}

.qt.qetl.mapped.enum.test_a_column_on_a_second_domain_comes_back_as_symbols:{[t]
    {[d]
        l:.qt.qetl.mapped.enum.local d;
        r:(l`runs_all) 1;
        m:(l`runs_all) 2;
        .qunit.assertEquals[exec t from m where c in `sym`source;"ss";"sym and source are symbols, not enumerations or positions on ",d];
        .qunit.assertEquals[r`source;`VEN1`VEN2`VEN1`VEN2`VEN1`VEN2;"source, decoded against venue"];
        b:(l`tob_at) 1;
        .qunit.assertEquals[asc distinct b`source;`VEN1`VEN2;"the books carry the venues that were written"];
        .qunit.assertEquals[(type b`source;type b`sym);11 11h;"both are plain symbol columns"];
        v:(l`tob_at_venues) 1;
        .qunit.assertEquals[asc distinct v`source;enlist `VEN2;"a venue filter names the second domain's symbols; the absent one adds nothing"]} each .qt.qetl.mapped.enum.dirs`sym`instr}

.qt.qetl.mapped.enum.test_a_probe_the_domain_lacks_matches_nothing_and_leaves_the_domain_files_alone:{[t]
    {[d]
        before:.qt.qetl.mapped.enum.domains d;
        l:.qt.qetl.mapped.enum.local d;
        n:.qt.qetl.mapped.enum.native d;
        after:.qt.qetl.mapped.enum.domains d;
        .qunit.assertTrue[before~after;"sym, venue and instr are the same bytes after the searches, local and loaded: on ",d];
        .qunit.assertEquals[count (l`runs_absent) 1;0;"an absent first key has no run: no error"];
        .qunit.assertEquals[count (l`tob_at_absent) 1;0;"an absent sym is priced against nothing"];
        .qunit.assertEquals[count (l`win_events_absent) 1;0;"nor does it open a window"];
        r:(l`keys_for) 1;
        .qunit.assertEquals[r`sym;`USDJPY`USDJPY;"keys_for gives the present sym's runs and ignores the absent one"];
        a:(l`asof_absent_null) 1;
        .qunit.assertTrue[all null a`quoted;"an absent sym, an absent venue and a null sym are no book"];
        .qunit.assertTrue[(l`runs_absent)~n`runs_absent;"and the same where the HDB is loaded"]} each .qt.qetl.mapped.enum.dirs`sym`instr}

.qt.qetl.mapped.enum.test_a_null_probe_matches_nothing_and_leaves_the_rest_alone:{[t]
    {[d]
        l:.qt.qetl.mapped.enum.local d;
        r:(l`runs_null) 1;
        .qunit.assertEquals[r`sym;`EURUSD`EURUSD;"(null; EURUSD) finds EURUSD's two runs and nothing for the null: on ",d];
        .qunit.assertEquals[count (l`runs_only_null) 1;0;"a null alone matches no run (a null first key is not `all`)"] ;
        b:(l`tob_at_null) 1;
        .qunit.assertEquals[distinct b`sym;enlist `EURUSD;"the null probe prices nothing, EURUSD still prices"];
        e:(l`win_events_null) 1;
        .qunit.assertEquals[distinct e`sym;enlist `EURUSD;"a null among the symbols of a window read is no symbol"]} each .qt.qetl.mapped.enum.dirs`sym`instr}

/ The heap a search adds over a partition of two million rows: retained heap, and the widest value `plain` was asked to decode.
/ @return a table: how, probes, books, runs, used, widest - one row per measurement, the control last
.qt.qetl.mapped.enum.measure:{[]
    dir:(.qt.qetl.mapped.enum.dirs`scratch),"/hdb_big";
    .qt.qetl.mapped.enum.child "build ",dir," 350000 1 sym";
    out:.qt.qetl.mapped.enum.child "heap ",dir;
    system "rm -rf ",dir;
    r:out where out like "RESULT|*";
    if[0=count r; '"run_mapped_enum heap: no result - ",last out];
    value each 7_/:r}

.qt.qetl.mapped.enum.test_a_searchs_heap_follows_its_probes_and_not_the_column:{[t]
    m:.qt.qetl.mapped.enum.measure[];
    ctl:first select from m where how=`control;
    s:select from m where not how=`control;
    .qunit.assertTrue[(ctl`used)>=8*2100000 div 2;"the control: decoding the column once adds at least half its size, so the measurement sees a copy (",string[ctl`used],")"];
    .qunit.assertEquals[count s;4;"native and local, at two probe counts"];
    .qunit.assertTrue[all (s`used)<1000000;"a search retains well under a megabyte over 2.1 million rows: ",", " sv string s`used];
    .qunit.assertTrue[all (s`widest)<=16;"and `plain` is only ever asked for runs and probes (widest ",string[max s`widest],"), never a column"];
    small:first select from s where probes=50, how=`local;
    large:first select from s where probes=400, how=`local;
    .qunit.assertTrue[(large`used)<=(small`used)+400*(large`books)-small`books;"eight times the probes grows the heap by a few hundred bytes a book matched, not by the column"];
    .qunit.assertTrue[all (s`runs)=6;"over the same 2.1 million rows: three syms on two venues"]}
