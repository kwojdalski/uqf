/ segment_registry.q - flow segmentation as a declared configuration: five registries and the segmentation that names one of each
/ (.qetl.segment, #3014).
/ .
/ To segment flow is to group it by how it BEHAVES, above all by its markout curve - the move of the price after a trade, at each
/ horizon. The grouping is a choice with five independent parts, declared the way a markout's reference is (reference_variant.q):
/ .
/   ENTITY   who is segmented: the key columns of the thing that gets a segment - one trade, a venue, later a client
/   FEATURE  a registered pure function over an entity's trades and their markouts, naming the columns it reads
/   WINDOW   how many trades of an entity count, and how much: the whole set of a one-trade entity, a trailing period, a decay
/   MODEL    a registered rule from features to a segment: `tiers[edges]` by rule, `kmeans[k]` by fit (lib/ml)
/   LABEL    the name a segment earns: from its centroid curve's shape (informed, fast_reverting, noise) or declared
/ .
/ A SEGMENTATION names one of each, with the statistics that go with it (the least sample an entity needs, how a small sample is
/ shrunk toward the population, whether trades are weighted by notional, how far back the model is fitted). It is validated when
/ it is registered, every refusal naming the part, and CONTENT-ADDRESSED: its config_id is the digest of what it declares, so a
/ changed part - a feature's parameter, the model's k, a label's threshold - is a new id and a row says which it was made under.
/ .
/ Each registered part carries a `revision`: the calculation behind its name. Changing the code of a feature without bumping its
/ revision would leave two different calculations under one id, so a revision is part of the content, as config_markout's
/ code_revision is.
/ .
/ A part is given as its name (its defaults) or as `name`params!(name; a dictionary overriding the defaults). The stored form of a
/ part is the triple (name; revision; completed params), so a list of parts is a list of triples and never a table: a list of
/ dictionaries sharing their keys collapses into one in q.
/ .
/ This file is the REGISTRIES and the validation. The first entries are segment_library.q; fitting and assigning is segment_run.q;
/ the lib/ml loader is segment_ml.q.

\d .

/ The registered entities: name -> (enlisted) `keys`many`revision`: keys the trade-table columns that identify one, many whether it
/ is made of many trades.
.qetl.segment.entities:(`symbol$())!()

/ The registered features: name -> `needs`defaults`role`level`many`revision`check`fn. needs: the trade-table columns it reads.
/ role: `distance (it is a coordinate in the model's space) or `describe (it is carried to the output and never measured).
/ level: `trade (fn returns one row per trade, which the framework aggregates per entity) or `entity (fn returns one row per
/ entity). many: it needs an entity of many trades. fn {[t;ctx;params]} returns a table of float (or, for describe, symbol) columns. reach
/ {[params]} is how far before a trade the feature reads the market (segment_market.q): a timespan, zero when it reads none or the book at
/ the trade alone - the key a registration may leave out (#3051), which is then {[p] 0D}.
.qetl.segment.features:(`symbol$())!()

/ The registered windows: name -> `many`defaults`revision`check`fn`reach. fn {[age;params]} returns a float weight per trade from how
/ long before the as-of instant it was made. reach {[params]} is the history the window needs, a timespan a segmentation's fit_span must
/ cover: the key a registration may leave out, which is then {[p] 0D} and holds the fit_span to nothing.
.qetl.segment.windows:(`symbol$())!()

/ The registered models: name -> `defaults`revision`centroids`needs_ml`check`segments`rows`fit`assign. segments {[params]} is how many
/ segments it makes when its params say (null when the fit decides); rows {[params]} is the fewest entities a fit needs. fit {[ctx;params]} returns the model's own part (k, centroids); assign {[model;ctx]} returns a table of
/ segment, distance, margin and confidence per entity. ctx holds x (the standardised, weighted matrix), raw and columns.
.qetl.segment.models:(`symbol$())!()

/ The registered labels: name -> `defaults`revision`needs_curve`needs_centroids`check`segments`fn. segments {[params]} is how many
/ segments it names (null when it names any number); fn {[model;params]} returns a symbol per segment.
.qetl.segment.labels:(`symbol$())!()

/ The registered segmentations: name -> (enlisted) `config_id`spec: the id, and the completed declaration it is the digest of.
.qetl.segment.segmentations:(`symbol$())!()

/ The calculation's revision: bumped by a change to how the framework fits, standardises or assigns that no part's declaration
/ shows, so two runs of different code never share a config_id.
.qetl.segment.code_revision:1

/ The snapshot kinds: a segmentation's configuration, and a fitted model.
.qetl.segment.kind:`flow_segmentation
.qetl.segment.model_kind:`flow_model

/ Private: refuse a registration whose name is not a non-null symbol.
/ @private
.qetl.segment.require_name:{[what;name]
    if[not $[-11h=type name; not null name; 0b]; '"segment: the ",what,"'s name must be a non-null symbol"];
    name}

/ Private: the check every part may declare, an empty string or the reason the params are refused.
/ @private
.qetl.segment.require_check:{[what;name;chk]
    if[not (::)~chk; if[not .qetl.declared.callable chk; '"segment: ",what," ",string[name]," declares a check that is not a function"]];
    chk}

/ Register an entity.
/ @param name the entity's name
/ @param def a dictionary: keys (the trade-table columns that identify one), many (1b when it is made of many trades) and revision
/ @return name
/ @throws error when the definition is malformed
/ @eg .qetl.segment.add_entity[`eg_entity;`keys`many`revision!(enlist `venue;1b;1)]  ->  `eg_entity
.qetl.segment.add_entity:{[name;def]
    .qetl.segment.require_name["entity";name];
    if[not (99h=type def) and (asc key def)~asc `keys`many`revision; '"segment: entity ",string[name]," must define exactly keys, many and revision"];
    if[not (11h=type def`keys) and 0<count def`keys; '"segment: entity ",string[name],"'s keys must be a non-empty symbol list of trade columns"];
    if[not -1h=type def`many; '"segment: entity ",string[name],"'s many must be a boolean"];
    if[not -7h=type def`revision; '"segment: entity ",string[name],"'s revision must be a long"];
    .qetl.segment.entities[name]:enlist `keys`many`revision#def;
    name}

/ Register a feature.
/ @param name the feature's name
/ @param def a dictionary: needs, defaults, role, level, many, revision, check ((::) for none) and fn, and optionally reach
/ @return name
/ @throws error when the definition is malformed
/ @eg .qetl.segment.add_feature[`eg_feature;`needs`defaults`role`level`many`revision`check`fn!(enlist `size;(`symbol$())!();`distance;`trade;0b;1;(::);{[t;ctx;p] ([] eg:t`size)})]  ->  `eg_feature
.qetl.segment.add_feature:{[name;def]
    .qetl.segment.require_name["feature";name];
    want:`needs`defaults`role`level`many`revision`check`fn;
    / `reach` is the one key a feature may leave out: it reads no market, and is registered as reading none
    if[(99h=type def) and (asc key def)~asc want; def:def,enlist[`reach]!enlist {[p] 0D}];
    if[not (99h=type def) and (asc key def)~asc want,`reach; '"segment: feature ",string[name]," must define exactly ",(", " sv string want),", and optionally reach"];
    if[not .qetl.declared.callable def`reach; '"segment: feature ",string[name],"'s reach must be a function of the params"];
    if[not (11h=type def`needs) and 0<count def`needs; '"segment: feature ",string[name],"'s needs must name the trade columns it reads"];
    if[not (99h=type def`defaults) and 11h=abs type key def`defaults; '"segment: feature ",string[name],"'s defaults must be a dictionary of symbol to value"];
    if[not (def`role) in `distance`describe; '"segment: feature ",string[name],"'s role must be `distance or `describe"];
    if[not (def`level) in `trade`entity; '"segment: feature ",string[name],"'s level must be `trade or `entity"];
    if[not -1h=type def`many; '"segment: feature ",string[name],"'s many must be a boolean"];
    if[not -7h=type def`revision; '"segment: feature ",string[name],"'s revision must be a long"];
    .qetl.segment.require_check["feature";name;def`check];
    if[not .qetl.declared.callable def`fn; '"segment: feature ",string[name],"'s fn must be a function of the trades, the context and the params"];
    .qetl.segment.features[name]:enlist def;
    name}

/ Register a window.
/ @param name the window's name
/ @param def a dictionary: many (1b for an entity of many trades), defaults, revision, check ((::) for none) and fn, and optionally reach
/ @return name
/ @throws error when the definition is malformed
/ @eg .qetl.segment.add_window[`eg_window;`many`defaults`revision`check`fn!(1b;(`symbol$())!();1;(::);{[age;p] (count age)#1f})]  ->  `eg_window
.qetl.segment.add_window:{[name;def]
    .qetl.segment.require_name["window";name];
    want:`many`defaults`revision`check`fn;
    if[(99h=type def) and (asc key def)~asc want; def:def,enlist[`reach]!enlist {[p] 0D}];
    if[not (99h=type def) and (asc key def)~asc want,`reach; '"segment: window ",string[name]," must define exactly ",(", " sv string want),", and optionally reach"];
    if[not .qetl.declared.callable def`reach; '"segment: window ",string[name],"'s reach must be a function of the params"];
    if[not -1h=type def`many; '"segment: window ",string[name],"'s many must be a boolean"];
    if[not (99h=type def`defaults) and 11h=abs type key def`defaults; '"segment: window ",string[name],"'s defaults must be a dictionary of symbol to value"];
    if[not -7h=type def`revision; '"segment: window ",string[name],"'s revision must be a long"];
    .qetl.segment.require_check["window";name;def`check];
    if[not .qetl.declared.callable def`fn; '"segment: window ",string[name],"'s fn must be a function of the trades' ages and the params"];
    .qetl.segment.windows[name]:enlist def;
    name}

/ Register a model.
/ @param name the model's name
/ @param def a dictionary: defaults, revision, centroids (1b when it fits centroids), needs_ml (1b when it needs lib/ml), check, segments, rows, fit and assign
/ @return name
/ @throws error when the definition is malformed
/ @eg .qetl.segment.add_model[`eg_model;`defaults`revision`centroids`needs_ml`check`segments`rows`fit`assign!((`symbol$())!();1;0b;0b;(::);{[p] 0N};{[p] 1};{[ctx;p] ()!()};{[model;ctx] ()})]  ->  `eg_model
.qetl.segment.add_model:{[name;def]
    .qetl.segment.require_name["model";name];
    want:`defaults`revision`centroids`needs_ml`check`segments`rows`fit`assign;
    if[not (99h=type def) and (asc key def)~asc want; '"segment: model ",string[name]," must define exactly ",", " sv string want];
    if[not (99h=type def`defaults) and 11h=abs type key def`defaults; '"segment: model ",string[name],"'s defaults must be a dictionary of symbol to value"];
    if[not -7h=type def`revision; '"segment: model ",string[name],"'s revision must be a long"];
    if[not all -1h=type each def`centroids`needs_ml; '"segment: model ",string[name],"'s centroids and needs_ml must be booleans"];
    .qetl.segment.require_check["model";name;def`check];
    if[not all .qetl.declared.callable each def`segments`rows`fit`assign; '"segment: model ",string[name],"'s segments, rows, fit and assign must be functions"];
    .qetl.segment.models[name]:enlist def;
    name}

/ Register a label.
/ @param name the label's name
/ @param def a dictionary: defaults, revision, needs_curve, needs_centroids, check, segments and fn
/ @return name
/ @throws error when the definition is malformed
/ @eg .qetl.segment.add_label[`eg_label;`defaults`revision`needs_curve`needs_centroids`check`segments`fn!((`symbol$())!();1;0b;0b;(::);{[p] 0N};{[model;p] `x})]  ->  `eg_label
.qetl.segment.add_label:{[name;def]
    .qetl.segment.require_name["label";name];
    want:`defaults`revision`needs_curve`needs_centroids`check`segments`fn;
    if[not (99h=type def) and (asc key def)~asc want; '"segment: label ",string[name]," must define exactly ",", " sv string want];
    if[not (99h=type def`defaults) and 11h=abs type key def`defaults; '"segment: label ",string[name],"'s defaults must be a dictionary of symbol to value"];
    if[not -7h=type def`revision; '"segment: label ",string[name],"'s revision must be a long"];
    if[not all -1h=type each def`needs_curve`needs_centroids; '"segment: label ",string[name],"'s needs_curve and needs_centroids must be booleans"];
    .qetl.segment.require_check["label";name;def`check];
    if[not all .qetl.declared.callable each def`segments`fn; '"segment: label ",string[name],"'s segments and fn must be functions"];
    .qetl.segment.labels[name]:enlist def;
    name}

/ A registered part's definition, or a refusal naming the registry's contents.
/ @param what the kind of part, for the message
/ @param reg the registry
/ @param name the part's name
/ @return the definition dictionary
/ @throws error when nothing is registered under that name
/ @eg (.qetl.segment.part_def["entity";.qetl.segment.entities;`trade])`many  ->  0b
.qetl.segment.part_def:{[what;reg;name]
    if[not name in key reg; '"segment: ",what," ",string[name]," is not registered - registered: ",", " sv string key reg];
    first reg name}

/ A part as the segmentation stores it: its name, the revision of its calculation and its params completed with the defaults.
/ @param what the kind of part, for the messages
/ @param reg the registry it is resolved in
/ @param spec a name, or a dictionary of name and optionally params
/ @return the triple (name; revision; params)
/ @throws error when the part is not registered, names a parameter it lacks or gives one the wrong type, or its own check refuses it
/ @eg (.qetl.segment.part["window";.qetl.segment.windows;`single])0  ->  `single
.qetl.segment.part:{[what;reg;spec]
    d:$[-11h=type spec; enlist[`name]!enlist spec; spec];
    if[not (99h=type d) and (11h=type key d) and `name in key d; '"segment: a ",what," is a name, or a dictionary of `name and `params"];
    if[count extra:(key d) except `name`params; '"segment: a ",what," has no key ",(", " sv string extra)," - only `name and `params"];
    nm:d`name;
    def:.qetl.segment.part_def[what;reg;nm];
    given:$[`params in key d; d`params; (`symbol$())!()];
    if[(99h=type given) and 0=count given; given:(`symbol$())!()];
    if[not (99h=type given) and 11h=abs type key given; '"segment: ",what," ",string[nm],"'s params must be a dictionary of symbol to value"];
    / an entity has no parameters, and no check
    want:$[`defaults in key def; def`defaults; (`symbol$())!()];
    if[count extra:(key given) except key want; '"segment: ",what," ",string[nm]," has no parameter ",", " sv string extra];
    ks:key given;
    kind:{abs type x};
    if[count bad:ks where not (kind each given ks)=kind each want ks;
        '"segment: ",what," ",string[nm],"'s parameter ",(", " sv string bad)," must have the type of its default"];
    params:want,given;
    msg:$[not `check in key def; ""; (::)~def`check; ""; (def`check) params];
    if[count msg; '"segment: ",what," ",string[nm],": ",msg];
    (nm;def`revision;params)}

/ The keys a segmentation declares, those it must, and what an omitted optional one is.
.qetl.segment.required:`entity`features`window`model`label`input
.qetl.segment.defaults:`min_sample`shrink`weighting`weights`fit_span`min_fit!(1;0f;`notional;(`symbol$())!`float$();7D;30)

/ Refuse parts that do not fit each other: a feature of many trades on one trade, a window that is not for the entity, a label that reads what
/ the features and the model do not give, names for the wrong number of segments.
/ @param who the message prefix
/ @param ent the entity's triple (name; revision; params)
/ @param fnames the features' names
/ @param win the window's triple
/ @param mdl the model's triple
/ @param lab the label's triple
/ @return null
/ @throws error naming the pair that does not fit
/ @eg .qetl.segment.check_pairs["segment: eg ";(`trade;1;()!());enlist `size;(`single;1;()!());(`tiers;1;`column`edges!(`size_log;enlist 0f));(`named;1;enlist[`names]!enlist `a`b)]
.qetl.segment.check_pairs:{[who;ent;fnames;win;mdl;lab]
    edef:.qetl.segment.part_def["entity";.qetl.segment.entities;ent 0];
    fdefs:.qetl.segment.part_def["feature";.qetl.segment.features;] each fnames;
    wdef:.qetl.segment.part_def["window";.qetl.segment.windows;win 0];
    mdef:.qetl.segment.part_def["model";.qetl.segment.models;mdl 0];
    ldef:.qetl.segment.part_def["label";.qetl.segment.labels;lab 0];
    if[not any ({x`role} each fdefs)=`distance; 'who,"needs a feature that is measured: every one of its features only describes"];
    if[count need_many:fnames where ({x`many} each fdefs) and not edef`many;
        'who,"feature ",(", " sv string need_many)," needs an entity of many trades, and ",string[ent 0]," is one trade"];
    if[(wdef`many)<>edef`many;
        'who,"window ",string[win 0],$[wdef`many; " is for an entity of many trades, and "; " is for one trade, and "],string[ent 0],$[edef`many; " is many trades"; " is one trade"]];
    reads_market:fnames where {[d] .qetl.segment.market.reads d`needs} each fdefs;
    if[(edef`many) and 0<count reads_market;
        'who,"feature ",(", " sv string reads_market)," reads the market's state at a trade, and ",string[ent 0]," is many trades: a mean over them would average past a trade with no book"];
    if[(ldef`needs_curve) and not `markout_curve in fnames; 'who,"label ",string[lab 0]," reads the markout curve, and no feature is markout_curve"];
    if[(ldef`needs_centroids) and not mdef`centroids; 'who,"label ",string[lab 0]," reads centroids, and model ",string[mdl 0]," has none"];
    / a model gives the segment counts it may make (one, or the candidates a silhouette chooses between); a label that names a fixed number
    / needs the model to make exactly that, not sometimes
    nm:(),(mdef`segments) mdl 2;
    nl:(ldef`segments) lab 2;
    if[not any null nm,nl; if[not nm~enlist nl; 'who,"label ",string[lab 0]," names ",string[nl]," segments, and model ",string[mdl 0]," makes ",$[1=count nm; string first nm; "one of ",", " sv string nm]]];
    }

/ Check a segmentation's statistics - the input, the least sample, the shrinkage, the weighting, the weights, the fit window - and complete the weights.
/ @param who the message prefix
/ @param d the declaration with its defaults
/ @param ent the entity's triple
/ @param mdl the model's triple
/ @param fnames the features' names
/ @return the weight of each feature, a float per feature, 1 where none was declared
/ @throws error naming the statistic that is not what it must be
/ @eg .qetl.segment.check_statistics["segment: eg ";.qetl.segment.defaults,enlist[`input]!enlist `crypto_trade_markout;(`trade;1;()!());(`tiers;1;`column`edges!(`size_log;enlist 0f));enlist `size]
.qetl.segment.check_statistics:{[who;d;ent;mdl;fnames]
    edef:.qetl.segment.part_def["entity";.qetl.segment.entities;ent 0];
    mdef:.qetl.segment.part_def["model";.qetl.segment.models;mdl 0];
    if[not $[-11h=type d`input; not null d`input; 0b]; 'who,"input must be the non-null name of the markout table it reads"];
    if[not $[-7h=type d`min_sample; d[`min_sample]>=1; 0b]; 'who,"min_sample must be a long of 1 or more"];
    if[not $[-9h=type d`shrink; d[`shrink]>=0f; 0b]; 'who,"shrink must be a float of 0 or more"];
    if[not d[`weighting] in `notional`equal; 'who,"weighting must be `notional or `equal"];
    if[not edef`many; if[(1<>d`min_sample) or (0f<>d`shrink) or `notional<>d`weighting; 'who,"min_sample, shrink and weighting need an entity of many trades, and ",string[ent 0]," is one trade"]];
    / finite too (#3389): range_from-0Wn wraps, and the fit read rows from 1734
    if[not $[-16h=type d`fit_span; (d[`fit_span]>0D) and d[`fit_span]<0Wn; 0b]; 'who,"fit_span must be a positive, finite timespan"];
    if[not $[-7h=type d`min_fit; d[`min_fit]>=1; 0b]; 'who,"min_fit must be a long of 1 or more"];
    needed:(mdef`rows) mdl 2;
    if[d[`min_fit]<needed; 'who,"min_fit ",string[d`min_fit]," is below the ",string[needed]," entities model ",string[mdl 0]," needs to fit"];
    w:d`weights;
    if[not $[(99h=type w) and 11h=abs type key w; 1b; 0b]; 'who,"weights must be a dictionary of feature to float"];
    if[count bad:(key w) except fnames; 'who,"weights name ",(", " sv string bad)," which is not one of its features"];
    / a float ATOM, finite (#3389): a list died with a bare 'type, and 0w made every coordinate inf
    if[count nonpos:(key w) where not -9h=type each value w; 'who,"weight of ",(", " sv string nonpos)," must be a float"];
    if[any 0f>=value w; 'who,"weights must be positive"];
    if[count inf:(key w) where 0w=value w; 'who,"weight of ",(", " sv string inf)," must be finite"];
    wts:fnames!(count fnames)#1f;
    wts[key w]:value w;
    wts}

/ Private: refuse a window that needs more history than the fit_span, which is all a source reads before the window it assigns: it was
/ accepted, and judged its entities over less history than the config_id names.
/ @private
.qetl.segment.check_reach:{[who;win;span]
    reach:((.qetl.segment.part_def["window";.qetl.segment.windows;win 0])`reach) win 2;
    if[reach>span; 'who,"window ",string[win 0]," needs ",string[reach]," of history, and fit_span ",string[span]," is all that is read - raise fit_span or shorten the window"];
    }

/ A segmentation's completed declaration, validated, without registering it: the content its config_id is the digest of.
/ @param name the name the declaration is refused under
/ @param def the declaration: entity, features, window, model, label and input, and optionally min_sample, shrink, weighting, weights, fit_span and min_fit
/ @return a dictionary of the completed parts (each the triple name, revision, params) and statistics
/ @throws error naming the segmentation and the part when anything is missing, unregistered, mistyped or inconsistent with another part
/ @eg (.qetl.segment.complete[`eg_seg;`entity`features`window`model`label`input!(`trade;`markout_curve`size;`single;`kmeans;`curve_shape;`crypto_markout)])`min_fit  ->  30
.qetl.segment.complete:{[name;def]
    .qetl.segment.require_name["segmentation";name];
    who:"segment: ",string[name]," ";
    if[not (99h=type def) and 11h=type key def; 'who,"must be a dictionary of symbol to declaration"];
    .qetl.declared.refuse_unknown["segment: ",string name;"a segmentation";def;.qetl.segment.required,key .qetl.segment.defaults];
    if[count miss:.qetl.segment.required where not .qetl.segment.required in key def; 'who,"is missing ",", " sv string miss];
    d:.qetl.segment.defaults,def;
    fl:$[11h=abs type d`features; (),d`features; d`features];
    if[0=count fl; 'who,"needs at least one feature"];
    ent:.qetl.segment.part["entity";.qetl.segment.entities;d`entity];
    feats0:.qetl.segment.part["feature";.qetl.segment.features;] each fl;
    / a describing feature (venue, sym) is never measured, so its place in the list defines nothing: they follow the measured ones, in the order the features were registered, and
    / the same segmentation is one config_id however it was written. A measured feature's place is the model's column order, which is the model
    describing:`describe=({[f] (.qetl.segment.part_def["feature";.qetl.segment.features;f 0])`role} each feats0);
    named:feats0 where describing;
    feats:(feats0 where not describing),named iasc (key .qetl.segment.features)?named[;0];
    win:.qetl.segment.part["window";.qetl.segment.windows;d`window];
    mdl:.qetl.segment.part["model";.qetl.segment.models;d`model];
    / kmeans's k is a SET of candidates (its fit takes them distinct and ascending): one spelling of it, so one config_id however it was
    / written - 3 and enlist 3, 3 5 and 5 3 3 - and a model stored under one spelling is found under any (#3197). Indexed, not asc: no s#.
    if[`kmeans=mdl 0; mdl[2;`k]:{[k] k:distinct (),k; k:k iasc k; $[1=count k; first k; k]} mdl[2]`k];
    lab:.qetl.segment.part["label";.qetl.segment.labels;d`label];
    fnames:feats[;0];
    if[not (count fnames)=count distinct fnames; 'who,"names a feature twice"];
    .qetl.segment.check_pairs[who;ent;fnames;win;mdl;lab];
    wts:.qetl.segment.check_statistics[who;d;ent;mdl;fnames];
    .qetl.segment.check_reach[who;win;d`fit_span];
    / a describing feature is never measured: a weight on it was accepted, ignored, and changed the config_id (#3262)
    if[count dw:(key d`weights) inter named[;0]; 'who,"weights name ",(", " sv string dw),", which only describe - a describing feature is never measured, so it takes no weight"];
    `code_revision`input`entity`features`window`model`label`min_sample`shrink`weighting`weights`fit_span`min_fit!(
        .qetl.segment.code_revision;d`input;ent;feats;win;mdl;lab;d`min_sample;d`shrink;d`weighting;wts;d`fit_span;d`min_fit)}

/ Register a segmentation: validate it and record its completed declaration under its content-addressed id.
/ @param name the segmentation's name
/ @param def the declaration, as complete takes it
/ @return name
/ @throws error as complete does
/ @eg .qetl.segment.define[`eg_seg;`entity`features`window`model`label`input!(`trade;`markout_curve`size;`single;`kmeans;`curve_shape;`crypto_markout)]  ->  `eg_seg
.qetl.segment.define:{[name;def]
    spec:.qetl.segment.complete[name;def];
    .qetl.segment.segmentations[name]:enlist `config_id`spec!(.qetl.snapshot.id_of[.qetl.segment.kind;spec];spec);
    name}

/ A registered segmentation: its id and completed declaration.
/ @param name a registered segmentation
/ @return a dictionary: config_id, spec
/ @throws error naming the registered segmentations when nothing is registered under that name
/ @eg ((.qetl.segment.def `public_trade_curve)`spec)`input  ->  `crypto_trade_markout
.qetl.segment.def:{[name]
    if[not name in key .qetl.segment.segmentations; '"segment: ",string[name]," is not a registered segmentation - registered: ",", " sv string key .qetl.segment.segmentations];
    first .qetl.segment.segmentations name}

/ The id a registered segmentation's rows are stamped with.
/ @param name a registered segmentation
/ @return its config_id
/ @eg .qetl.segment.config_id[`public_trade_curve] like "flow_segmentation_*"  ->  1b
.qetl.segment.config_id:{[name] (.qetl.segment.def name)`config_id}

/ Record a segmentation's declaration durably, before any row naming its id is published (config_snapshot.q).
/ @param name a registered segmentation
/ @param reason why it is being recorded, a non-empty string
/ @return the snapshot id
/ @throws error when the snapshot cannot be recorded
/ @eg .qetl.segment.pin[`public_trade_curve;"example"] like "flow_segmentation_*"  ->  1b
.qetl.segment.pin:{[name;reason]
    d:.qetl.segment.def name;
    .qetl.snapshot.record_as[d`config_id;.qetl.segment.kind;d`spec;.z.u;reason]}

\d .
