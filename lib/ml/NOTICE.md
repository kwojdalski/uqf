# ml - vendoring notice

Vendored from https://github.com/KxSystems/ml at release `4.1.0`, commit
`5509fa6cfc454c68bf3441672fe1a26cb5a19088` (2026-10-15). Distributed under the
Apache License 2.0; the full text is at `lib/ml/LICENSE-ml` (upstream's
`LICENSE`, renamed to match this tree's other vendored licences).

The release carries three modules: `ml/` (the toolkit, namespace `.ml`),
`nlp/` (`.nlp`) and `automl/` (`.automl`, built on the other two). All three
were copied.

## What was NOT vendored

- `.git/` history.
- Four example models under `ml/examples/models/` that deserialise through
  Python's pickle: `sklearnModel.pkl`, `pythonModel.pkl`, `theanoModel.pkl` and
  `torchModel.pt`. Loading a pickle executes code chosen by whoever wrote it,
  and these are opaque binaries this tree has no way to review. Upstream's
  `ml/registry/tests/registry.t` loads `sklearnModel.pkl`; that test will not
  run from this copy without fetching the file from upstream at the commit
  above.

Everything else is byte-for-byte upstream, including its own `.gitignore`
files; the test data directories those ignore were added to this repository
explicitly, because upstream tracks them.

## Status here

One part of it is used: **k-means and the silhouette score**, by flow segmentation
(`src/etl/core/segment_ml.q`, #3014). The code loads, on first use and not at
startup, `ml/ml.q` and four clustering files - `ml/clust/utils.q`, `kdtree.q`,
`kmeans.q` and `score.q` - and calls `.ml.clust.kmeans.fit` and
`.ml.clust.silhouette`. Those need no Python bridge: `ml/ml.q` looks for PyKX or
embedPy and refuses to load without one, which `segment_ml.q` satisfies with a
placeholder that is removed again once `ml.q` has loaded, because the rest of the
toolkit (`util/utils.q`, called at load) really does need the bridge and is not
loaded. Verified on KDB-X; not verified on PeachQ.

A release carries exactly those five files and, with them, `LICENSE-ml` and this
notice - the Apache 2.0 licence must travel with them. `segment_ml.q` declares
the list (`.qetl.segment.ml.shipped`) and the release payload reads it
(`VENDORED_LIB_FILES` in `python/uqs/src/uqs/deploy/payload.py`, #3042), so a
tree without flow segmentation ships none of `lib/ml`. Nothing else of the toolkit is loaded
by this repository, and `ml/init.q`, `nlp/` and `automl/` still need a Python
bridge (PyKX or embedPy) and the packages in `requirements.txt`.
