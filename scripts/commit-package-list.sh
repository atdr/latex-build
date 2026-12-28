#!/usr/bin/env bash
# Commits a changed package list and pushes it to the branch the run built.
#
# Saving the list must not stop the PDF publishing, so every way out is a
# warning, never a failure.
#
# A push can be refused for two reasons, handled differently:
#   - the branch moved during the build: a commit pushed meanwhile, or another
#     run's package list (a manual update_packages run and a push run can
#     overlap). The commit is replayed onto it, up to three times.
#   - a ruleset or branch protection forbids pushing to it directly (main in a
#     repo whose changes land through pull requests). The commit goes to a
#     branch kept for that purpose instead, with a link to its pull request,
#     and its name is the step output package_list_branch.
set -euo pipefail

# annotate TITLE MESSAGE: GitHub decodes %25, %0D and %0A in the message, so
# a % in a branch name or an encoded link has to be escaped
annotate() { echo "::warning title=$1::${2//%/%25}"; }
warn() { annotate "Package list not committed" "$1"; }

# git add refuses a path that .gitignore covers
if ! git add "$PACKAGE_LIST"; then
  warn "Could not add ${PACKAGE_LIST} to a commit; a .gitignore rule probably covers it."
  exit 0
fi
git diff --cached --quiet && exit 0
bot='github-actions[bot]'
git config user.name "$bot"
git config user.email "41898282+$bot@users.noreply.github.com"
git commit --quiet -m "chore: update TeX Live package list"
# Before any replay below, so its parent is the commit this run built
commit=$(git rev-parse HEAD)

remote="https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git"
err="$RUNNER_TEMP/package-list-push.err"
push() {
  git push "${@:2}" "$remote" "$1" 2> "$err" && return 0
  cat "$err" >&2
  return 1
}

# GitHub names a rule refusal in the push's output: GH013 for a ruleset, GH006
# for classic branch protection. A branch that merely moved is a plain
# non-fast-forward, which neither code appears in.
refused_by_rule() {
  grep -E 'GH013|GH006' "$err" > /dev/null
}

# A branch name can hold characters that mean something in a URL, such as #
encode() { jq -rn --arg ref "$1" '$ref | @uri | gsub("%2F"; "/")'; }

# The open pull request from branch $1, or the page that opens one. The job's
# token can read pull requests only in a public repository; in a private one
# this is always the compare page, which links to an open one itself.
pull_request_url() {
  local url compare
  url=$(gh api --method GET "repos/$GITHUB_REPOSITORY/pulls" \
    -f state=open -f base="$GITHUB_REF_NAME" \
    -f head="${GITHUB_REPOSITORY%%/*}:$1" \
    --jq '.[0].html_url // empty' 2> /dev/null) || url=
  compare="$(encode "$GITHUB_REF_NAME")...$(encode "$1")"
  echo "${url:-$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/compare/$compare?expand=1}"
}

# Points the run at the pull request for branch $1; $2 says what became of
# the list
report_branch() {
  local url
  url=$(pull_request_url "$1")
  annotate "Package list on another branch" \
    "${GITHUB_REF_NAME} does not accept direct pushes. $2 Pull request: $url"
  {
    echo "### Package list"
    echo
    echo "\`${GITHUB_REF_NAME}\` does not accept direct pushes. $2" \
      "[Pull request]($url)"
  } >> "$GITHUB_STEP_SUMMARY"
}

# How many commits $1 has that the commit built does not. GitHub counts them,
# as the checkout is shallow; empty if it gives no answer.
commits_ahead() {
  gh api "repos/$GITHUB_REPOSITORY/compare/$(git rev-parse "$commit~1")...$1" \
    --jq .ahead_by || true
}

# Whether $1 is this workflow's own commit, changing the list alone. The
# committer is checked as well as the author, since amending keeps the author.
is_own_commit() {
  [ "$(git log -1 --format='%an|%cn' "$1")" = "$bot|$bot" ] \
    && git diff --quiet "$1~1" "$1" -- . ":(exclude)$PACKAGE_LIST"
}

# One branch for each branch built and package list, reused by every run until
# its pull request is merged. The list's path is part of the name since a
# caller that builds several documents calls this workflow once per document,
# and each list needs a branch of its own.
push_to_list_branch() {
  local list branch ref lease ahead note
  list=$(printf '%s' "$PACKAGE_LIST" | git hash-object --stdin | cut -c1-7)
  branch="chore/update-texlive-packages-${GITHUB_REF_NAME}-$list"
  ref="refs/heads/$branch"

  # Again when another run pushes between the fetch and the push
  for _ in 1 2 3; do
    # A failed fetch counts as no branch: the empty lease then refuses the
    # push if there is one after all
    lease=
    note=
    if git fetch --quiet "$remote" "$ref" 2> /dev/null; then
      lease=$(git rev-parse FETCH_HEAD)
      ahead=$(commits_ahead "$lease")
      # The same list, from the same starting point, needs no new commit. If
      # the branch built has changed its own list since, the old commit would
      # conflict with it, so that one is replaced. So is one already merged
      # (and since reverted), which leaves nothing to open a pull request for.
      if [ "$ahead" != 0 ] \
        && git diff --quiet "$commit" "$lease" -- "$PACKAGE_LIST" \
        && git diff --quiet "$commit~1" "$lease~1" -- "$PACKAGE_LIST"; then
        echo "package_list_branch=$branch" >> "${GITHUB_OUTPUT:-/dev/null}"
        report_branch "$branch" "\`$branch\` already has the new package list."
        return
      fi
      # A slower run of an older commit must not undo a newer one's list
      if [ "$(git rev-parse "$commit~1")" != "$(git rev-parse "$lease~1")" ] \
        && git merge-base --is-ancestor "$commit~1" "$lease~1"; then
        report_branch "$branch" "The new package list was not pushed, since \`$branch\` was made from a later commit."
        return
      fi
      # Nothing is lost with a branch already merged. Otherwise it must be
      # exactly one commit ahead, and that one this workflow's.
      if [ "$ahead" != 0 ] \
        && { [ "$ahead" != 1 ] || ! is_own_commit "$lease"; }; then
        report_branch "$branch" "The new package list was not pushed, since \`$branch\` may have changes that this workflow did not make. Merge or delete that branch."
        return
      fi
      # A push made with this token starts no workflow
      note=" If its pull request is already open, close and reopen it to run its checks."
    fi

    if push "$commit:$ref" "--force-with-lease=$ref:$lease"; then
      echo "package_list_branch=$branch" >> "${GITHUB_OUTPUT:-/dev/null}"
      report_branch "$branch" "The new package list was pushed to \`$branch\`.$note"
      return
    fi
    refused_by_rule && break
  done
  warn "${GITHUB_REF_NAME} does not accept direct pushes, and pushing the package list to $branch failed too."
}

# Fully qualified, so a tag with the branch's name can never be the target
ref="refs/heads/${GITHUB_REF_NAME}"
for _ in 1 2 3; do
  push "HEAD:$ref" && exit 0
  if refused_by_rule; then
    push_to_list_branch
    exit 0
  fi
  git fetch --quiet "$remote" "$ref" || {
    warn "Could not fetch ${GITHUB_REF_NAME} to replay the package list commit."
    exit 0
  }
  # Compared with the list this commit started from, not merged: two
  # different lists can merge cleanly into one neither run compiled with. A
  # list changed upstream is kept as it is.
  if ! git diff --quiet HEAD~1 FETCH_HEAD -- "$PACKAGE_LIST"; then
    warn "${GITHUB_REF_NAME} gained its own ${PACKAGE_LIST} change during this build, so that one is kept. Run with update_packages if it is missing a package."
    exit 0
  fi
  # Upstream left the list alone, so this replays cleanly. A rebase that
  # never started (a dirty tracked build output, say) has nothing to abort,
  # so the abort is best effort.
  git rebase --quiet FETCH_HEAD || {
    git rebase --abort 2> /dev/null || true
    warn "Could not replay the package list commit onto ${GITHUB_REF_NAME}."
    exit 0
  }
done
warn "${GITHUB_REF_NAME} kept moving; gave up pushing the package list after 3 tries."
