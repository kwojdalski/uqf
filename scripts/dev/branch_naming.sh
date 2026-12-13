#!/usr/bin/env bash
# Enforce git-username/branch-name on the branch a commit is made on, renaming
# a branch that lacks the prefix. Run by the branch-naming-with-git-username
# hook; tested by scripts/dev/tests/test_branch_naming.py.
branch=$(git rev-parse --abbrev-ref HEAD)
if [[ "$branch" == "HEAD" ]]; then
  exit 0  # Detached (a rebase, a checkout of a commit): no branch to name
fi
if [[ "$branch" == "master" || "$branch" == "main" || "$branch" =~ ^release/ ]]; then
  exit 0  # Skip check for protected branches
fi

# Try to get GitHub username from various sources
github_username=""

# Method 1: the git remote URL. Local and free, and the login for a personal repository
# or fork (the usual remote here); the OWNER of a clone of someone else's repository or of
# an organization's is not the login, and that clone has to be named by Method 2 (`gh auth
# login` and a remote the owner of which is not you). An ssh:// URL's port (`github.com:22/
# owner/repo`) is not the owner (D02).
# This runs FIRST because the API call below costs ~0.57s of
# network per commit, which measured as more than every test in
# this repository combined.
remote_url=$(git config --get remote.origin.url 2>/dev/null || echo "")
if [[ "$remote_url" =~ github\.com(:[0-9]+/|[:/])([^/:]+)/ ]]; then
  github_username="${BASH_REMATCH[2]}"
fi

# Method 2: ask GitHub, for a remote this cannot parse.
if [[ -z "$github_username" ]] && command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  github_username=$(gh api user --jq '.login' 2>/dev/null)
fi

# Method 3: normalized git config user.name. Last resort, because
# it is a display name and need not match the GitHub login - here
# it yields "krzysztofwojdalski" where the login is "kwojdalski",
# which would rename a correctly-named branch.
if [[ -z "$github_username" ]]; then
  github_username=$(git config user.name | tr '[:upper:]' '[:lower:]' | sed 's/[^a-z0-9._-]//g')
fi

if [[ -z "$github_username" ]]; then
  echo "❌ Could not determine GitHub username"
  echo "Try: gh auth login, or ensure remote origin points to GitHub"
  exit 1
fi

# Already under the user's prefix: left alone, whatever follows it (a second
# slash, a `+`) - renaming it would give username/username/... (D07).
if [[ "$branch" == "$github_username"/* ]]; then
  exit 0
fi
if [[ "$branch" =~ ^[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+$ ]]; then
  branch_username=$(echo "$branch" | cut -d'/' -f1)
  echo "❌ Branch username '$branch_username' doesn't match GitHub username '$github_username'"
  exit 1
fi

# Auto-rename branch to include GitHub username
new_branch="${github_username}/${branch}"
echo "🔄 Renaming branch from '$branch' to '$new_branch'"
if ! git branch -m "$new_branch"; then
  echo "❌ Could not rename branch '$branch' to '$new_branch'"
  exit 1
fi
echo "✅ Branch renamed to follow convention with GitHub username"
