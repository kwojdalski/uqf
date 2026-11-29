/ segment_ml.q - the KX ML toolkit (lib/ml), loaded when a segmentation needs it (.qetl.segment.ml, #3014).
/ .
/ k-means is not written here: it is `.ml.clust.kmeans` from the vendored toolkit (lib/ml/ml/clust), and so is the silhouette score a
/ model's k is chosen by. This file only brings them in, and refuses by name when they are not there.
/ .
/ WHAT IS LOADED, AND WHY NOT THE WHOLE TOOLKIT. ml/init.q loads fifteen modules, and ml/ml.q at its head insists on a Python
/ bridge (PyKX or embedPy) that the rest of the toolkit's utilities (util/utils.q) then call at load. Clustering needs none of
/ it: ml.q (the `.ml` namespace and its helpers) and four clust files - utils, kdtree, kmeans, score - and those are all a release
/ carries (.qetl.segment.ml.shipped, below). ml.q's bridge test is passed by a placeholder `.p.e` that is in place only while
/ ml.q loads and is taken out after, so nothing downstream thinks a bridge exists.
/ .
/ LOADED ON FIRST USE, not at startup: a process that never fits a k-means never pays for the load, and one without lib/ml still
/ starts and still runs every rule-based model. It is found from the working directory, the repository root, as lib/unparse is.

\d .

/ Where the toolkit is, relative to the repository root. A test points it somewhere else to see the refusal.
.qetl.segment.ml.root:"lib/ml"

/ The files clustering needs, below the root: ml.q first, then the clust files in the order clust/init.q loads them.
.qetl.segment.ml.files:("ml/ml.q";"ml/clust/utils.q";"ml/clust/kdtree.q";"ml/clust/kmeans.q";"ml/clust/score.q")

/ What a release carries of lib/ml, and so the one list of it (#3042): the licence and notice Apache 2.0 asks to travel with the
/ copy, then the files above. Registered, as it loads, with the vendored files the tree needs (.qetl.load.vendored), which the
/ release payload reads through the q facts - so a tree without flow segmentation ships no lib/ml, with nothing else to edit.
.qetl.segment.ml.shipped:(.qetl.segment.ml.root,"/"),/:("LICENSE-ml";"NOTICE.md"),.qetl.segment.ml.files
.qetl.load.vendored:distinct .qetl.load.vendored,.qetl.segment.ml.shipped

/ The root the toolkit in this process was loaded from, empty before the first load.
.qetl.segment.ml.loaded_from:""

/ Which of the files clustering needs are not under the root.
/ @return the missing paths, as strings; empty when the toolkit is complete
/ @eg .qetl.segment.ml.missing[]
.qetl.segment.ml.missing:{[]
    paths:(.qetl.segment.ml.root,"/"),/:.qetl.segment.ml.files;
    paths where {[p] ()~key hsym `$p} each paths}

/ Bring in the toolkit's clustering, once, or refuse naming what is missing.
/ @param who what needs it, for the message: a model's name
/ @return 1b once the clustering is loaded
/ @throws error naming who and the missing files when lib/ml is absent or incomplete, or when it fails to load
/ @eg .qetl.segment.ml.require `kmeans
.qetl.segment.ml.require:{[who]
    root:.qetl.segment.ml.root;
    if[(.qetl.segment.ml.loaded_from~root) and `fit in key `.ml.clust.kmeans; :1b];
    if[count miss:.qetl.segment.ml.missing[];
        '"segment: model ",string[who]," needs lib/ml, the vendored KX ML toolkit, and ",(", " sv miss)," ",$[1=count miss;"is";"are"]," not there - a checkout has lib/ml, and a release ships the files clustering needs"];
    bridge:`e in key `.p;
    if[not bridge; `.p.e set {'"no python bridge"}];
    r:@[{system "l ",x; ""};(root,"/",first .qetl.segment.ml.files);{x}];
    if[not bridge; @[{delete e from `.p};::;{}]];
    if[count r; '"segment: model ",string[who]," needs lib/ml, and loading ",root,"/",(first .qetl.segment.ml.files)," failed: ",r];
    {[root;f] system "l ",root,"/",f}[root] each 1_.qetl.segment.ml.files;
    .qetl.segment.ml.loaded_from:root;
    1b}

\d .
