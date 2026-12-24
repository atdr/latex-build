#!/usr/bin/env bash
# With open_pull_request, opens a pull request for the branch (LIST_BRANCH)
# that commit-package-list.sh pushed the package list to, unless it has one.
#
# Opening one needs two things of the caller, either of which can be missing:
# pull-requests: write on the calling job, and the repository setting that
# lets GitHub Actions create pull requests. The list is already pushed and
# the PDF published, so every way out is a warning, never a failure.
set -euo pipefail

# report WARNING_TITLE MESSAGE [URL]: on the run and in its summary; a notice
# when the title is empty
report() {
  local level="warning title=$1"
  [ -n "$1" ] || level="notice title=Package list pull request"
  echo "::$level::$2${3:+ $3}"
  {
    echo "### Package list pull request"
    echo
    echo "$2${3:+ [Pull request]($3)}"
  } >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
}

repo="repos/$GITHUB_REPOSITORY"
err=$(mktemp)
trap 'rm -f "$err"' EXIT

compare="$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/compare"
refused() {
  cat "$err" >&2
  report "No pull request for the package list" "Could not open a pull request for \`$LIST_BRANCH\`: $(tail -n 1 "$err"). The calling job needs \`pull-requests: write\`, and the repository's Actions settings must allow GitHub Actions to create pull requests. Open it by hand: $compare/$GITHUB_REF_NAME...$LIST_BRANCH?expand=1"
  exit 0
}

# Prints "open URL" for the open pull request, or "closed URL" for one that
# was closed without merging this same commit: someone decided against it, so
# opening another on every run would only be a nuisance
existing() {
  local sha
  sha=$(gh api "$repo/git/ref/heads/$LIST_BRANCH" --jq .object.sha) || return
  gh api --method GET "$repo/pulls" -f state=all -f per_page=100 \
    -f base="$GITHUB_REF_NAME" \
    -f head="${GITHUB_REPOSITORY%%/*}:$LIST_BRANCH" --jq "
      (map(select(.state == \"open\"))[0]
        | select(.) | \"open \" + .html_url),
      (map(select(.state == \"closed\" and .merged_at == null
          and .head.sha == \"$sha\"))[0]
        | select(.) | \"closed \" + .html_url)"
}

found=$(existing 2> "$err") || refused
# The open one comes first
read -r state url <<< "$found"
case "$state" in
  open)
    report "" "\`$LIST_BRANCH\` already has a pull request." "$url"
    exit 0
    ;;
  closed)
    report "" "The pull request for this package list was closed without merging, so no new one was opened. Reopen it if you want the list." "$url"
    exit 0
    ;;
esac

# GitHub starts no workflow for what this token does
body="The build regenerated \`$PACKAGE_LIST\`, the TeX Live packages it installs, but \`$GITHUB_REF_NAME\` does not accept direct pushes. Until this is merged, every build regenerates the list again, which takes a few minutes.

If no checks run here, approve them if GitHub asks, or close and reopen this pull request.

Opened by [this run]($GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID)."
if url=$(gh api "$repo/pulls" -f base="$GITHUB_REF_NAME" \
  -f head="$LIST_BRANCH" -f title="chore: update TeX Live package list" \
  -f body="$body" --jq .html_url 2> "$err"); then
  report "" "Opened a pull request for \`$LIST_BRANCH\`." "$url"
  exit 0
fi
# Another run can have opened it since the look above
found=$(existing 2> /dev/null) || refused
read -r state url <<< "$found"
[ "$state" = open ] || refused
report "" "\`$LIST_BRANCH\` already has a pull request." "$url"
