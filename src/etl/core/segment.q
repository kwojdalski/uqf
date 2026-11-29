/ segment.q - flow segmentation's one loader (.qetl.segment, #3014, #3042): src/etl/init.q names this file and no other of it.
/ .
/ Flow segmentation is a LEAF: nothing else in the tree calls .qetl.segment, so the feature can be taken out whole. This file is
/ what makes that one step on the core side - delete it, its line in src/etl/init.q and the files it loads, and no other loader
/ names any of them. The rest of the removal (its job, its table, its port, its docs) is listed in docs/guides/flow-segmentation.md
/ ("Removing flow segmentation"), and tests/qrun/test_segmentation_removal.py performs it on a copy of the tree to show the rest
/ still loads, regenerates and passes - and fails when some other file has come to depend on it.
/ .
/ The ORDER: the registries and their validation, the lib/ml loader, the first registered parts, the features of the market's state, then fitting and assigning, the
/ assignment of a trade whose curve is still arriving (the live job's arithmetic), the drift of live assignment from a model's fit (#3056), the reads `uqs segment` makes (#3053), the invented flow the examples use, and last the
/ shipped segmentations, which name registered parts. After config_snapshot.q (a fitted model and a configuration are recorded as
/ snapshots) and declaration_load.q (the segmentations directory is globbed the way the variants are); before the declarations,
/ since a source and a worker name a segmentation.
/ .
/ What stays when it goes: the numerical primitives in the quant library (.qf.math in src/foundation/clusters.q, .qf.exec's
/ markout curve shape in src/execution/markout_curve.q), which are library code with their own tests and no knowledge of this.

\l src/etl/core/segment_registry.q
\l src/etl/core/segment_ml.q
\l src/etl/core/segment_library.q
\l src/etl/core/segment_market.q
\l src/etl/core/segment_run.q
\l src/etl/core/segment_live.q
\l src/etl/core/segment_drift.q
\l src/etl/core/segment_tools.q
\l src/etl/core/segment_demo.q
.qetl.load.one each .qetl.load.dir_files "src/etl/core/segmentations";
