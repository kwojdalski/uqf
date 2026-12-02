# Documentation preferences

What the maintainer has asked for, and asked against, when documentation
changed. Read by `docs-maintainer` before it edits anything.

**This file holds PREFERENCES, never facts about the code.** A preference is
something only the maintainer can tell you --- how the repository should be
framed, what belongs in a heading, which files are off-limits. A fact --- what a
function is called, what a command's arguments are, whether a gate exists --- is
re-verified against the tree every time, because a remembered fact is weaker
evidence than the source and goes stale silently. Every wrong claim this
repository's docs have carried came from asserting a fact from memory or a grep
instead of reading the path.

**Entries are deleted when superseded, not accumulated.** A rule nobody applies
is worse than no rule: it makes the file long enough that the next reader skims
it, which costs the rules that do matter.

Each entry names the instance that prompted it, so a reader can judge whether it
still applies rather than obeying it blindly.

--------------------------------------------------------------------------------

## Framing

**The repository is several components, not one library.** Lead with the span ---
data engineering, the quant library, data processing, operational tooling ---
and let the quant modules be one section among several.

> *2026-09-16.* The README opened "A q/kdb+ library of quantitative-finance
> functions strictly scoped to eFX" with a table of the twelve pricing modules
> as its third section. Asked for: "there should be rather implication that this
> repo consists of many different components for data engineering, quant, data
> processing, data science etc". `Modules` became `Quant modules` and a
> `Components` section was added above it.

**Examples cover the components, not just the quant library.** A Quick start
showing three pricing calls tells someone who came for the pipeline framework
that it does not exist.

> *2026-09-17.* Quick start was three `.qf.px`/`.qf.exec` calls. Now four entry
> points: price something, run the fleet, run a backfill, run the tests.

**Say what is verified, not that it is the only possibility.** A requirement
stated as "you need X" and "this tree targets X alone" claims two things and
establishes one. Separate them: what the tree is verified against, and what it
could plausibly run on, with the evidence for each.

> *2026-09-17.* Asked: "suggest that kdb-x is preferred but there are also other
> free implementation that could possibly work". `## Requirements` said "You
> need KDB-X". Checking found the quant library loads on a third-party q while
> the full suite does not complete, and that `scripts/test.sh` had read
> `$Q`/`$QHOME` all along --- so the override existed and was simply
> undocumented.

## Structure

**A heading names a section; it does not restate its content.** If the first
paragraph already says it, the heading should not.

> *2026-09-16.* `## Config generation: never edit the vendored tree` →
> `## Config generation`. The section's own first paragraph already said the
> vendored files are never written to.

**Reference material goes in its own file, not inline.** Detail someone consults
deliberately should not sit in the path of someone reading past it.

> *2026-09-17.* 95 lines of per-dependency licensing moved from `README.md` to
> `LICENSING.md`, leaving three lines and a link.

**A document whose title states a status must be re-read when that status
changes.** Otherwise it goes on asserting the old one from the table of
contents, where it is read most and checked least.

> *2026-09-22.* `docs/ROADMAP.md` said `Status: implemented` at line 8 and had a
> "Still to do" section whose first item was headed `— DONE.`; 136 of its 146
> lines were built candidates. Cut to the three items actually open.

**Reasoning belongs in one place, next to the code it explains.** A design
argument repeated in a document and in a module header will be updated in one of
them.

> *2026-09-22.* `docs/prompts/` held three LLM implementation briefs for
> features since built and tested; deleted, and the `"prompts"` entry in
> `check.py doc-references`'s `EXCLUDED_DIRS` with them. `README.md`'s "Further
> reading" was a second copy of `docs/README.md`'s index and had already drifted ---
> it said five directories where the map said four, and omitted five guides.
> Collapsed to the four-question table and a link.

**One page per running service, in `docs/services/`.** What a service computes,
how it is built, why, and how to run it live together on that service's page -
not split between a guide and an architecture note, and not as a section of the
stack guide. `architecture/` is for decisions that cut across services;
`guides/uqs.md` is for operating the stack as a whole.

> *2026-09-23.* Asked: "don't you think that architecture and guides have
> overlapping items thematically like FX-positions service vs cross-arbitrage".
> The FX positions page sat in `architecture/`, the superbook and
> cross-arbitrage pages in `guides/`, and five more services were sections of
> `uqs.md`. All seven became `docs/services/` pages.

**A directory index is one table: what each directory is for, and what is in it,
in the same row.** Name each page with a few words, not a sentence; the page's
own opening says the rest.

> *2026-09-24.* `docs/README.md` had "Where a document goes" (a table of the six
> directories) and "What is where" (a paragraph per directory, one gloss per
> page). Asked: "merge where a document goes with what is where ... What is
> where should be in the table just more concise". Now one table with a Pages
> column. The table had also said "Five directories" over six rows.

**A page about this tree's own system is not an integration because it runs on a
vendored platform.** The running stack is uqf's; TorQ is what it runs on. What
the stack is and why it is wired that way is architecture; its generated process
table is reference.

> *2026-09-24.* Asked: "don't you think that integrations/torq document could be
> elsewhere?". `docs/integrations/torq/` held the stack page and the process
> table and nothing else. They became `architecture/stack.md` and
> `reference/processes.md`, and `integrations/` went. The stack page's manual
> start commands, which predated start profiles and said "three spare" where the
> registry has one, gave way to a pointer at `guides/uqs.md`'s profiles.

**A document that says it is frozen and non-authoritative is not kept as the
thing the code cites.** Remove it, and remove its ids with it, keeping the rule
each citation stated. A citation should resolve to something that is maintained -
or to the code that enforces the rule.

> *2026-09-24.* Asked: "could you also remove front end requirements file".
> `docs/reference/frontend-requirements.md` called itself "frozen and
> non-authoritative", reconstructed from screen photographs of an unreachable
> repository, yet ~140 `FE-nn` citations across ~40 files pointed into it.
> Chosen over leaving them dangling: strip every `FE-nn` and `B0`..`B5` phase
> label, keep the sentence's own rule, and where a note needs a pointer, point
> at `src/etl/core/source_contract.q`, which enforces it.
>
> *2026-09-25.* Asked: "remove etl framework requirements doc ... and all
> references ... at least not in docs".
> `docs/reference/etl-framework-requirements.md` went the same way: every link
> to it and every `ETL-nn` citation in `docs/`, the README and `.claude/`
> removed, each sentence keeping its rule. The ~300 `ETL-nn` citations in code
> comments and error messages were left, as asked - then removed the same day on
> a follow-up ("strip ETL-nn from code too"), with a one-off renumbering script
> (since deleted) and its CI step, which existed only to keep that spelling.

**A quick start is what a first run needs, and nothing else.** Migration notes
for old installs, install internals and the reasoning behind a behaviour go
elsewhere: the migration notes nowhere (the code refuses and prints the fix),
the internals to an Installing section, and the reasoning to the module that
implements it, which in this tree already holds it.

> *2026-09-30.* Asked for advice on shortening sections, then for the proposals.
> `guides/uqs.md`'s Quick start was 161 lines: two package renames, the data
> directory's two moves, `.pth` and console-script internals, zsh completion's
> first-TAB fix and `clean --match`. Now 20 lines, with an Installing section
> and `### Cleaning up` under Commands. `### monitor1` and
> `### CLI's own logging` were cut to what the user sees; their arguments were
> already in `stack/monitor_budget.py`, `logger/floats.py` and
> `stack/startup.py`. Start-order paragraphs that had drifted into the timeout
> section went back to the section they describe, the port table got its own
> heading, and six claim-style headings became names
> (`### Started is not the same as fed` -> `### Idle subscribers`).

**A user guide says what is, not how it came to be.** "It used to...", "until
#NNN", which bug a check was added for, and why an alternative was rejected
belong in the code comment or the commit, not in the page a user reads to get
something done. One rule stated once, linked from elsewhere.

> *2026-10-05.* Asked: "update documentation but please be concise actually try
> to remove some elements that may be duplicated or not essential from the
> perspective of the user". `guides/uqs.md` 1156 -> ~950 lines and
> `guides/new-pipeline.md` 804 -> ~740, mostly history and rationale;
> `python/uqs/README.md` cut to layout and testing, since the guide covers use;
> the authority split and the tickerplant invariants stated once and linked.

**Say how to do a thing, not what the reader can see for themselves.** No copy
of a command's `--help` or output, no list of what a test file checks, no
argument for why the tests are written as they are, no note about harmless
console noise. Point at `uqs --help` and `uqs <command> --help`, and write only
what running it cannot show: conventions shared across commands, and how
commands combine into a task.

> *2026-10-05.* `guides/uqs.md`'s `## Commands` was a ~100-line hand copy of
> every command's synopsis and options. Asked: "dont you think its not really
> needed in documentation? i mean i can always run it by myself". Replaced with
> a pointer to `--help`; the paragraph on `PROCS`, `--port` and `--export`,
> which no single command's help states, stayed. The same day, on request
> ("remove this please"): `services/markouts.md`'s `## Tests` list,
> `services/cross-arbitrage.md`'s "Why hand-computed test numbers" and
> `guides/uqs.md`'s "Known harmless warnings". Then asked: "dont you think that
> documentation is way too verbose? ... we can just mention ways of doing
> things".

**No prescriptive meta-rules about the documentation process itself.** Describe
what is, not how future documents must be filed.

> *2026-09-17.* `docs/README.md`'s "Adding a document" section --- which told
> the reader to ask which of five questions their document answered --- was
> removed on request: "remove this part plx".

## Scope

**Concise over complete.** Update what is stale and add as little as possible: a
short operational guide with one example per workflow, linking to references
instead of restating them. Implementation detail belongs in the code. Docs stay
lean: point at the source of truth (`--help`, the qDoc, the generated tables)
rather than restating it, narrate no history, and cut before adding.

> *2026-10-08.* Asked, for the deployment and sidecar docs (#846): "add as
> little as possible, I don't want to have too much in docs, be concise".
> `sidecar-bundles.md` went from 179 lines to about 90 with the same facts.

> *2026-10-13.* Asked, for a catch-up over a day of merged PRs (#1236): "Could
> you try to update documentation? Just remember that you should \[add\] as
> little as possible to the main text. I prefer to have a concise docs".
> Corrections and missing facts go in reference pages and tables; the README and
> main guides get a line at most.

> *2026-10-21.* Asked how to shorten the documentation, starting from the main
> README, and approved the plan: "i want it to be more concise". `README.md` 371
> -> ~180 lines, cut to the first-run path. PeachQ detail (mismatch refusal,
> pinned build and cache, override, no connection cap) moved to
> `reference/environment.md#peachq`; qDoc HTML generation to
> `reference/quant-modules.md#browsable-api-docs`; the browser-application
> section, contents list and CI-only PeachQ gate text were dropped.

> *2026-11-13.* `guides/uqs.md` had regrown to 2,621 lines. Asked, after a docs
> audit: "make sure it's more concise ... not all of stuff needs to be really in
> there ... don't remove a bunch of stuff that is sort of automated there /
> autogenerated ... diagrams should be there". Split into `uqs.md`, `hdb.md`,
> `runtimes-and-profiles.md`, `logs.md`, `connecting.md` and `reference/cli.md`,
> about 1,220 lines in all; `deploy.md` 1,396 -> ~400, `attach-existing-torq.md`
> 1,292 -> ~400. "Renamed spellings" (old flag names), refusal inventories and
> old-partition migration narratives went. Generated blocks, test-parsed tables,
> q-example and scaffold-transcript blocks and every diagram stayed.

> *2026-12-01.* Asked, for a pass over the guides: "it shouldn't be obese docs
> but rather lean ones". Applied by cutting each guide to what a reader cannot
> get from the environment: option lists, per-parameter detail and rationale the
> source header already holds went, and the gotchas, commands and refusals
> stayed.

**The README is a landing page, in plain literal English.** It says what uqf is,
shows a first run and routes to the page that owns each subject; detail it loses
moves to that page. No idioms, metaphors or slogans, so a reader whose first
language is not English meets no friction.

> *2026-12-02.* Asked (#3108): "make sure it's not too long and is not too
> idiomatic and should come with very good documentation in general". The
> 238-line README became ~140; requirements went to
> `reference/environment.md#prerequisites-not-configuration`, the test and hook
> commands to `CONTRIBUTING.md`, and the pricing and scaffold examples to
> `reference/quant-modules.md` and `scaffolding/README.md`.

**The presentation's appendix is where exhaustive detail goes, when asked.** The
narrative slides of `docs/presentation/uqf.qmd` stay short; a request for depth
is answered in the appendix at its end, one area per slide.

> *2026-10-13.* Asked (#1268) for a "very detailed description how this whole
> stack differs from vendored torq" in the presentation, against the usual
> preference for concise docs. Added as `# Appendix` slides after the existing
> ones, which were left as they were.

**Continuous integration is ours, not the reader's.** How CI runs, which gates
it applies and why are maintainer concerns; the documentation is for people
running and building on the stack. How to run the tests locally belongs in the
CONTRIBUTING.md ("Running the tests"); the README keeps one command under
Contributing.

> *2026-10-06.* `docs/guides/ci.md` sat among the user guides and on the docs
> site, mostly describing the workflow, its pinned tool versions and its gates.
> Asked for: "that's something that is onto us not end users". The page was
> deleted rather than moved, and the README lists the test selectors
> (`scripts/test.py --help` until #1808).

**Name the dependencies a documented command needs**, including the ones that
are missing, rather than assuming the reader has them.

> *2026-09-17.* Asked: "could you add qcon to dependencies".
> `torq-demo raw -- qcon` was documented while `qcon` ships with some kdb+
> distributions and not the KDB-X personal edition. Requirements now carries a
> per-component table saying which tool each part needs and whether it is
> required.

**Every command in a document is run before it is written down.**

> *2026-09-17.* Two of the Quick start commands were wrong: `query` had its
> argument form inverted, and the backfill invocation died at
> `.servers.startup[]` because a backfill registers with discovery and needs the
> fleet. Neither was catchable by a gate --- `check.py doc-references` verifies
> that `.q*` functions exist, not that a shell command works.

## What is not touched

**Vendored trees.** `lib/torq`, `lib/torq-finance-starter-pack` --- never
edited, including their own scripts and their own names.

**Historical records.** `CHANGELOG.md`. A changelog entry states what shipped on
a date; rewriting one makes the record claim something that never happened.

> *2026-09-24.* `docs/migrations/` was also on this list and is gone. It held
> two plans for aligning with a canonical upstream that has since been frozen,
> so they planned a migration that will never happen - a historical record of a
> future, which is the one kind this rule was not written for. Its `surfaces/`
> baseline was never historical at all and moved to `docs/reference/surfaces/`,
> where its being gated makes sense.

> *2026-09-17.* During the `torq-demo` → `uqs` rename the drift ledger was
> rewritten by the first pass and reverted for this reason, while the other
> historical files were left alone from the start. The maintainer was told which
> files still carry the old name and why, rather than the boundary being applied
> silently.

**Generated files.** `docs/man.q`, `docs/reference/processes.md`,
`src/etl/generated/pipeline_dag.q`, `docs/reference/surfaces/current/`. Edit the
source and regenerate; CI fails on a hand-edit.
