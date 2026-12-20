/ export_plant_schema.q - print, as JSON, every plant table's declared schema (#1781).
/ .
/ uqs reads which tables the plant carries, their columns in order, each
/ column's q type and attribute, and each nested column's element type. It
/ used to find them by matching `name:([]...)` in plant_tables.q's TEXT, so
/ `name: ([]...)` - which q loads the same - silently lost the table. Here q
/ evaluates the definitions and reports what it holds; uqs.model.plant_metadata
/ runs this, writes src/etl/generated/plant_schema.json from it and reads that.
/ .
/ It loads src/etl/plant_tables.q, after the .qetl.plant API it calls
/ (src/etl/plant_registry.q, #2503), and nothing else: no init.q, no feed, no
/ worker, no port. The registry, in turn, reads the vendored starter pack's
/ database.q ($TORQAPPHOME's when set) - trusted tree code, both of them.
/ A bundle's tables.q is validated as text first (stack/bundle_additions.py);
/ only then is it run here, in a temporary copy of plant_tables.q holding its
/ block, before the install writes anything (#3348), and again once installed.
/ .
/ Run from the tree's root: q <this file> -q

\l src/etl/plant_registry.q
\l src/etl/plant_tables.q
/ An attachment's tables in the pack's schema file, after the tree's own (#2801).
.qetl.plant.adopt_attached .qetl.plant.vendored_path;

/ The plant's own keyed registries, which are not tables a process holds.
.qschema.registries:`elements`sort_rules`conditions;

/ Keyed tables bound in .qetl.plant other than the registries. A tickerplant
/ table is unkeyed, so one of these is refused rather than dropped in silence.
.qschema.keyed:{[]
    n:(key `.qetl.plant) except .qschema.registries;
    n where {[x] v:get ` sv `.qetl.plant,x; $[99h=type v; 98h=type key v; 0b]} each n}

/ One table's declared schema: ordered columns with type char and attribute,
/ the nested columns' declared element types, the declared sort rule, the
/ time and instrument columns an own table is read by (#1869; "" for a
/ vendored one), its row-id column ("" for none) and its declared conditions
/ as (name; expression) pairs.
.qschema.table:{[t]
    m:0!meta .qetl.plant.schema t;
    nested:exec column!element from .qetl.plant.elements where table=t;
    sorting:exec flip (string column; string att) from .qetl.plant.sort_rules where table=t;
    / Read columns are a fact about this tree's own tables; a starter pack's
    / (another pack's quote may have no time column) is not read by them.
    own:not t in .qetl.plant.vendored;
    conditions:exec flip (string name; expr) from .qetl.plant.conditions where table=t;
    `name`vendored`columns`nested`sorting`time_column`instrument_column`row_ids`conditions!(
        string t;
        t in .qetl.plant.vendored;
        {[c;ty;a] `name`type`attribute!(string c; enlist ty; string a)}'[m`c; m`t; m`a];
        (key nested)!enlist each value nested;
        sorting;
        $[own; string .qetl.plant.read_time_column t; ""];
        $[own; string .qetl.plant.read_instrument_column t; ""];
        @[{string .qetl.plant.row_ids x};t;""];
        conditions)}

if[count k:.qschema.keyed[];
    -2 "export_plant_schema: keyed table(s) ",(", " sv string k)," in .qetl.plant - a plant table is unkeyed; the schema metadata does not carry keyed tables";
    exit 1];

/ Every other name bound in .qetl.plant - plant_registry.q's API and its
/ registries - which a table may not take (#1597): `uqs job new` refuses them.
.qschema.bindings:{[] string asc ((key `.qetl.plant) except `) except .qetl.plant.names[]}

-1 .j.j `tables`bindings!(.qschema.table each .qetl.plant.names[]; .qschema.bindings[]);
exit 0
