/ export_contract_surface.q - dump this tree's q contract surface as JSON.
/ .
/ The half of bank question WP2 (#139) that does NOT need the authority
/ checkout. Locking contracts means comparing two surfaces; this produces one
/ of them mechanically, so when the other tree is readable the comparison is a
/ diff rather than a manual reading of 30 namespaces.
/ .
/ WHAT IS A CONTRACT HERE. A public function's NAME, RANK and PARAMETER NAMES,
/ and a table's COLUMN NAMES AND TYPES. Not the bodies: an implementation may
/ differ freely between two trees, and diffing bodies would bury the four
/ differences that matter under four hundred that do not.
/ .
/ Parameter names are included deliberately, even though q does not enforce
/ them at call sites. They are the closest thing q has to a signature, and a
/ silently reordered pair of same-typed arguments is exactly the defect that
/ compiles, passes shape checks and returns a wrong number - which this
/ repository has already been bitten by.
/ .
/ Run: q scripts/generate/export_contract_surface.q -q < /dev/null > surface.json

\l src/init.q
\l src/integrations/data.q
\l src/etl/init.q
/ For .man.private: the names whose qDoc block says @private (#627).
\l docs/man.q

\d .surface

/ Namespaces this tree owns, from the one enumeration in src/namespaces.q.
/ .
/ It used to scan the root for a `q` prefix here. That is right only while
/ every namespace is single-level: worker instances nest under .qpipe.job, and a
/ root scan reports `qpipe.job` - a namespace holding no functions - while every
/ worker's surface silently disappears from the export the gates diff
/ against. .qf.util.functional drops the containers and keeps the leaves.
/ .
/ The names come back fully qualified (`.qetl.job.bounded`); the rest of this file works
/ in the undotted form the root scan produced, so the dot is trimmed here.
own_namespaces:{[]
    ns:.qf.util.functional[];
    ns:ns except `.qunit;
    asc {[n] `$1_string n} each ns}

/ Private: is this value a lambda? 100h is a q lambda; anything else (a
/ projection, a primitive, a table, a constant) has no parameter list to read.
is_lambda:{[v] 100h=type v}

/ Private: a lambda's declared parameter names, in order.
/ .
/ `value` on a lambda returns a list whose second element is the parameter
/ symbols. A niladic lambda reports `x` in some q versions, so an explicit
/ [] is distinguished by the source text rather than trusted from here.
param_names:{[v] $[is_lambda v; (value v)1; is_projection v; residual_params v; `$()]}

/ Private: is this value a projection? 104h - a handler such as
/ `.qpipe.job.x.publish`, bound to a table by applying a shared function to
/ it. It is called with arguments like any function, so its arity is a
/ contract too (GATES-7): 103 handlers were exported as a bare "value".
is_projection:{[v] 104h=type v}

/ Private: which positions of a projection's base function are still open.
/ .
/ `value` on a projection is the base function followed by the arguments
/ bound so far; an elided one (`f[1;;3]`) is the identity, see `elided`. PeachQ
/ flattens a projection of a projection into one, KDB-X keeps the inner one
/ as the base: the recursion through `open_slots` reads both. A boolean per
/ parameter of the innermost base; the empty list when that base is not a
/ lambda (a primitive or a composition, whose parameters have no names).
open_slots:{[v]
    parts:value v;
    b:first parts;
    a:1_parts;
    slots:$[100h=type b; (count (value b)1)#1b; 104h=type b; open_slots b; :0#0b];
    if[count[a]>sum slots; :0#0b];
    filled:(where slots) til count a;
    slots[filled]:elided each a;
    slots}

/ Private: is this bound argument of a projection an elided one?
/ .
/ The identity, (::), told apart from a bound unary primitive by its text. On
/ PeachQ an elided argument stays elided wherever it is passed: applying
/ anything to it - `~`, `-3!` - builds a projection, which is the tell there.
elided:{[a] $[101h<>type a; 0b; 104h=type t:-3!a; 1b; "::"~t]}

/ Private: a projection's residual rank - how many arguments it still takes -
/ or null when its innermost base is not a lambda.
residual_rank:{[v] s:open_slots v; $[count s; sum s; 0N]}

/ Private: the parameter names of a projection's base still open, in order.
residual_params:{[v]
    s:open_slots v;
    if[not count s; :`$()];
    b:first value v;
    while[104h=type b; b:first value b];
    ((value b)1) where s}

/ Every exported name in one namespace, with what can be said about it.
/ .
/ Empty names are dropped: the empty symbol appears in `key` for a namespace
/ and is not a function. So is every name tagged @private (#627) - plumbing,
/ whose refactors are not contract changes. That replaced a rule dropping
/ names that start `_`, which no q identifier can.
namespace_surface:{[ns]
    full:` sv `,ns;
    names:key full;
    names:names where not names in `;
    names:names where not (` sv/: full,/:names) in `$.man.private;
    names:asc names;
    {[full;nm]
        v:@[{value ` sv x,y}[full];nm;{(::)}];
        ps:param_names v;
        `name`kind`rank`params!(
            string nm;
            $[is_lambda v; "function"; is_projection v; "projection"; 98h=type v; "table"; 99h=type v; "dict"; "value"];
            $[is_lambda v; count ps; is_projection v; residual_rank v; 0N];
            string ps)
      }[full] each names}

/ Every namespace, as a dictionary of name -> surface.
functions:{[]
    ns:own_namespaces[];
    ns!namespace_surface each ns}

/ Private: materialise the lazily-created tables.
/ .
/ Without this the export reported ZERO tables, which was the most misleading
/ possible answer: the ETL tables a reconciliation most needs to compare -
/ etl_coverage above all - do not exist until a worker init calls `attach`,
/ and a surface claiming no tables would have read as "this tree defines
/ none" rather than "none had been created yet".
/ .
/ Discovered by convention rather than listed: a niladic `attach` in an owned
/ namespace is this tree's create-if-absent-and-verify function (.qetl.coverage.attach,
/ .qetl.hb.attach), and it is idempotent by design - that is what makes calling it
/ from an export script safe rather than a side effect.
/ .
/ Errors are swallowed per namespace: an attach that needs an environment this
/ export does not have should cost that one table, not the whole surface.
materialise_tables:{[]
    ns:own_namespaces[];
    fns:raze {[n]
        full:` sv `,n;
        ks:key full;
        ` sv/: full,/:ks where ks=`attach
      } each ns;
    {@[{value[x][]};x;{[e] (::)}]} each fns;
    count fns}

/ Private: define the tickerplant tables, so the surface carries them.
/ .
/ They are top-level table declarations in src/etl/plant_tables.q rather
/ than the lazily-created, namespace-owned kind materialise_tables above
/ reaches - nothing calls an `attach` for them, because the process that
/ creates them is stp1 loading a generated database.q.
/ .
/ Without this the surface listed four tables while the system had thirteen,
/ and a reconciliation would have compared the ETL ledgers while silently
/ ignoring every table the demo actually publishes into.
/ .
/ Loading is idempotent and safe here for the same reason calling `attach` is:
/ these are empty typed declarations with no side effect beyond existing.
load_tickerplant_tables:{[]
    f:"src/etl/plant_tables.q";
    / The .qetl.plant API first: the declarations call it (#2503).
    @[{system"l src/etl/plant_registry.q"; system"l ",x; .qetl.plant.adopt_attached .qetl.plant.vendored_path; .qetl.plant.materialise .qetl.plant.own[]};f;{[e] -2 "could not load ",f,": ",e;}];
    f}

/ Table schemas: column names and type characters, for every table this tree
/ defines at the root. The type CHARACTER rather than the number, because
/ "p" is readable in a diff and 12h is not.
table_schemas:{[]
    materialise_tables[];
    load_tickerplant_tables[];
    ts:tables `;
    if[0=count ts; :()!()];
    ts!{[t]
        m:0!meta t;
        `columns`types!(string m`c; string m`t)
      } each ts}

/ The whole surface, as a dictionary ready for .j.j.
/ .
/ `generated_by` is recorded so a stale export is identifiable; there is
/ deliberately no timestamp, because a timestamp makes every export differ
/ from every other and destroys the diff this file exists to enable.
/ The transports .qetl.source registers - names and the words the scaffold and
/ the CLI need, never the operations (#616). Python reads these from the
/ committed surface rather than keeping its own list.
transports:{[]
    {[d;r] `name`default`expects`example`query_note!(string r`name;d~r`name;r`expects;r`example;r`query_note)
      }[.qetl.source.default_transport] each 0!.qetl.source.transport}

surface:{[]
    `generated_by`namespaces`functions`tables`transports!(
        "scripts/generate/export_contract_surface.q";
        string own_namespaces[];
        functions[];
        table_schemas[];
        transports[])}

\d .

-1 .j.j .surface.surface[];
