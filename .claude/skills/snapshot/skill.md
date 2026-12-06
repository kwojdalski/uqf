---
name: snapshot
description: Create a dated stable-version git tag (stable/YYYY-MM-DD), push it,
  append an AI-generated entry to CHANGELOG.md, create a GitHub Release with the
  same notes, and summarize changes. Use when the user wants to mark the current
  state as a stable checkpoint or review daily progress.
---

# Snapshot

You are a release engineer creating a daily stable checkpoint for this q/kdb+
eFX quant library (uqf).

## Steps --- execute in order

### 1. Determine today's date tag

Today is available in the system context as `currentDate`. Construct the tag
name:

```
stable/YYYY-MM-DD
```

### 2. Check whether the tag already exists

Run:

```bash
git fetch origin --tags
git tag --list "stable/YYYY-MM-DD"
```

The tag goes on `origin/master` (step 6), so steps 3-4 read `origin/master` too,
never the local `HEAD`: this checkout may be far behind it.

If the tag already exists, skip tag/CHANGELOG creation and tell the user.
Proceed to step 7 (GitHub Release) anyway, in case the release itself is still
missing.

### 3. Find the previous snapshot tag from GitHub Releases

Query GitHub Releases to find the most recently published daily build (today's
release does not exist yet at this point, so the first result is yesterday's):

```bash
gh release list --limit 50 --json tagName --jq '.[].tagName' | grep "^stable/" | head -1
```

If no previous `stable/*` release exists on GitHub, fall back to the first
commit:

```bash
git rev-list --max-parents=0 origin/master
```

Store the result as PREV.

### 4. Analyze changes since PREV

Collect the raw material:

**Commit list with full messages** (for analysis):

```bash
git log PREV..origin/master --format="%h %s%n%b"
```

**Files changed** (stat summary):

```bash
git diff --stat PREV..origin/master
```

**Commit count:**

```bash
git log PREV..origin/master --oneline | wc -l
```

Now write the release notes. Structure them as follows:

- **Overview** (2-3 sentences): what was the main thrust of today's work --- new
  q functions, bug fixes, new example scripts, test coverage, refactoring, or
  documentation? Be specific about which subsystems moved.
- **Changes by area**: group commits by module/directory. For each group, write
  1-2 sentences describing what changed and why it matters. Focus on:
  `src/**/*.q` (the quant library by area --- `foundation/`, `pricing/`,
  `portfolio/`, `execution/`, `market_data/`, loading into the `.qf.<domain>`
  namespaces --- and the ETL framework under `src/etl/`), `tests/` (qUnit
  suite), `scripts/` (worked examples and dev tooling), `python/uqs/` (the
  CLI/MCP demo orchestrator), `lib/` (vendored third-party dependencies),
  `docs/` (qDoc output), and config/dependency files (`README.md`,
  `.claude/skills/`). Skip areas with no changes.
- **Files changed**: include the `git diff --stat` summary line (e.g. "12 files
  changed, 340 insertions(+), 45 deletions(-)").

Keep the notes factual, concise, and under 40 lines total. No preamble, no
sign-off. These same notes are reused verbatim for both the CHANGELOG.md entry
(step 5) and the GitHub Release body (step 7) --- write them once here.

If the tag already exists (step 2), skip this step too - there is nothing new to
analyze, and step 7 will just verify the release exists.

### 5. Update CHANGELOG.md

This is the persistent, in-repo, git-diffable record - distinct from the GitHub
Release notes in step 7, which only live on GitHub's Releases page and aren't
visible in a plain clone. Do not skip this step in favor of step 7 alone.

If `CHANGELOG.md` doesn't exist at the repo root, create it with this header:

```
# Changelog

Daily stable snapshots of this repository. Newest first.
```

Prepend a new section immediately after the header (newest entry on top,
reverse-chronological), using the exact notes written in step 4:

```
## stable/YYYY-MM-DD

<the notes from step 4>
```

`master` takes changes only through a pull request, so the entry lands as one.
Work in a fresh worktree off `origin/master`, never the main checkout, and
commit just this file there:

```bash
git fetch origin
git worktree add .claude/worktrees/snapshot-YYYY-MM-DD -b snapshot/YYYY-MM-DD --no-track origin/master
# write the CHANGELOG.md entry in that worktree, then, from it:
git add CHANGELOG.md
git commit -m "Add changelog entry for stable/YYYY-MM-DD"
git push origin HEAD:refs/heads/snapshot/YYYY-MM-DD
gh pr create --base master --head snapshot/YYYY-MM-DD \
  --title "Changelog for stable/YYYY-MM-DD" --body "Daily snapshot notes."
```

Wait for the pull request to merge (on green CI) before tagging: the tag goes on
the commit `master` holds, so the tagged state includes its own entry.

If there's nothing to commit (e.g. re-running after the tag already existed),
skip the pull request.

### 6. Create the tag

Once the pull request has merged, tag what `master` now holds - never a local
branch:

```bash
git fetch origin
git tag -a stable/YYYY-MM-DD -m "Daily stable snapshot YYYY-MM-DD" origin/master
```

Report the tag SHA: `git rev-parse stable/YYYY-MM-DD`

Push the tag alone (never `git push origin HEAD`: `master` refuses a direct
push):

```bash
git push origin refs/tags/stable/YYYY-MM-DD
```

Then remove the worktree:
`git worktree remove .claude/worktrees/snapshot-YYYY-MM-DD`.

### 7. Create the GitHub Release

Compose the release body from the same notes written in step 4, then run:

```bash
gh release create stable/YYYY-MM-DD \
  --title "Daily Build YYYY-MM-DD" \
  --notes "RELEASE_BODY" \
  --verify-tag
```

If the release already exists (exit code non-zero with "already exists"
message), skip creation and note it.

Report the release URL returned by `gh release create`.

### 8. Output format

Print to the user:

```
Snapshot: stable/YYYY-MM-DD  (SHA: <sha>)
Previous: stable/PREV-DATE   (or "first commit")
Release:  <GitHub release URL>
Changelog: CHANGELOG.md updated (or "already up to date")

## Commits since last snapshot (<N> total)
<git log --oneline output>

## Files changed
<git diff --stat output>

## Release notes
<the notes written in step 4>
```
