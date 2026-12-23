#!/usr/bin/env bash
# Runs scripts/publish-release.sh against a stub gh that records its calls and
# returns scripted results: a new release, a rebuild of an existing one, and
# the create race. Run from anywhere; needs only bash, git
# and jq.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
script="$repo_root/scripts/publish-release.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# A repository with one commit, for the script's git log
git init -q "$work/repo"
cd "$work/repo"
GIT_COMMITTER_DATE=2024-03-05T12:00:00Z git -c user.name=t \
  -c user.email=t@example.com commit -q --allow-empty -m init
export SHA
SHA=$(git rev-parse HEAD)
short=${SHA::7}
tag="build-$short"
touch doc.pdf

# The stub logs each call as one line, each argument quoted with printf %q so
# argument boundaries show. `view` fails the first
# VIEW_FAILS times, `create` fails when CREATE_FAILS is set.
mkdir "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%q ' "$@" >> "$GH_LOG"
echo >> "$GH_LOG"
case "$1 $2" in
  "release view")
    # The query of settle_flags, on state the scenario sets and the calls
    # below change
    if [[ "$*" == *isPrerelease* ]]; then
      for arg; do :; done
      jq -r "$arg" "$GH_STATE/release"
      # Another job acts after the first query, if the scenario says so
      if [ -n "${THEN:-}" ] && [ ! -e "$GH_STATE/then" ]; then
        touch "$GH_STATE/then"
        echo "$THEN" > "$GH_STATE/release"
      fi
      exit
    fi
    n=$(cat "$GH_STATE/views" 2> /dev/null || echo 0)
    echo $((n + 1)) > "$GH_STATE/views"
    [ "$n" -ge "${VIEW_FAILS:-0}" ]
    ;;
  "release create")
    [ -z "${CREATE_FAILS:-}" ]
    ;;
  "release edit")
    for arg; do
      case $arg in
        --prerelease) set_to=true ;;
        --prerelease=false) set_to=false ;;
        *) continue ;;
      esac
      jq ".isPrerelease = $set_to" "$GH_STATE/release" > "$GH_STATE/new"
      mv "$GH_STATE/new" "$GH_STATE/release"
    done
    ;;
  "api repos/"*)
    [ -n "${COMPARE:-}" ] || exit 1
    for arg; do :; done
    jq -r "$arg" <<< "$COMPARE"
    ;;
esac
STUB
chmod +x "$work/bin/gh"

export PATH="$work/bin:$PATH"
export ROOT_FILE=doc.tex
export GITHUB_SERVER_URL=https://github.com
export GITHUB_REPOSITORY=owner/repo
export GITHUB_REF_NAME=main
export TEXLIVE="TeX Live 2026"
export GH_LOG="$work/gh.log"
export GH_STATE="$work/state"
export GITHUB_OUTPUT="$work/output"

failures=0
fail() {
  echo "FAIL: $*"
  failures=$((failures + 1))
}

# run_case NAME EXPECTED_STATUS: runs the script with the scenario's env
run_case() {
  rm -rf "$GH_STATE"
  mkdir "$GH_STATE"
  echo "${RELEASE:-}" > "$GH_STATE/release"
  : > "$GH_LOG"
  : > "$GITHUB_OUTPUT"
  status=0
  "$script" > "$work/out.log" 2>&1 || status=$?
  if [ "$status" != "$2" ]; then
    fail "$1: exit status $status, expected $2"
    cat "$work/out.log"
  fi
}

# expect_log NAME LINE...: the recorded calls must equal LINEs, in order
expect_log() {
  local name=$1
  shift
  local want
  want=$(printf '%s\n' "$@")
  if [ "$(cat "$GH_LOG")" != "$want" ]; then
    fail "$name: unexpected gh calls"
    diff <(echo "$want") "$GH_LOG" || true
  fi
}

# expect_output NAME LINE...: the step outputs must equal LINEs, in order
expect_output() {
  local name=$1
  shift
  local want=
  [ "$#" -eq 0 ] || want=$(printf '%s\n' "$@")
  if [ "$(cat "$GITHUB_OUTPUT")" != "$want" ]; then
    fail "$name: unexpected step outputs"
    diff <(echo "$want") "$GITHUB_OUTPUT" || true
  fi
}

# line ARG...: one expected log line, quoted as the stub quotes it
line() {
  printf '%q ' "$@"
  echo
}

commit="[$short](https://github.com/owner/repo/commit/$SHA)"
notes="Compiled from main at $commit using TeX Live 2026."
title="Build $short (2024-03-05)"
view=$(line release view "$tag")
create=$(line release create "$tag" doc.pdf --target "$SHA" \
  --title "$title" --notes "$notes")
upload=$(line release upload "$tag" doc.pdf --clobber)
edit=$(line release edit "$tag" --notes "$notes")
outputs=("release_tag=$tag"
  "release_url=https://github.com/owner/repo/releases/tag/$tag")

# New release: no release yet, so create it and do not update
VIEW_FAILS=1 run_case create 0
expect_log create "$view" "$create"
expect_output create "${outputs[@]}"

# Rebuild of the same commit: replace the PDF and the notes, create nothing
VIEW_FAILS=0 run_case update 0
expect_log update "$view" "$upload" "$edit"
expect_output update "${outputs[@]}"

# A warning is added to the notes
WARNING="compiled with errors" VIEW_FAILS=1 run_case warning 0
warned="$notes"$'\n\n'"⚠️ compiled with errors"
expect_log warning "$view" "$(line release create "$tag" doc.pdf \
  --target "$SHA" --title "$title" --notes "$warned")"
expect_output warning "${outputs[@]}"

# Create race: another run created the release between our view and create,
# so create fails, the second view finds it, and the script updates it
VIEW_FAILS=1 CREATE_FAILS=1 run_case race 0
expect_log race "$view" "$create" "$view" "$upload" "$edit"
expect_output race "${outputs[@]}"

# Create fails and the release still does not exist: a real failure
VIEW_FAILS=2 CREATE_FAILS=1 run_case create-failure 1
expect_log create-failure "$view" "$create" "$view"
# A failed publish names no release
expect_output create-failure

# prerelease_on_errors. RELEASE is the release after this job's upload, and
# THEN what another job makes of it after this one first looks.
export PRERELEASE_ON_ERRORS=true
errors='doc.pdf (compiled with errors)'
# release PRERELEASE [LABEL]...: a release whose PDFs have these labels
release() {
  jq -cn --argjson prerelease "$1" '{isPrerelease: $prerelease,
    assets: [$ARGS.positional[] | {label: .}]}' --args "${@:2}"
}
other="b.pdf (compiled with errors)"
# What GitHub's compare API answers: compare STATUS AHEAD_BY [AUTHOR
# COMMITTER MESSAGE]...
compare() {
  jq -n --arg status "$1" --argjson ahead "$2" '{status: $status,
    ahead_by: $ahead, commits: [$ARGS.positional as $a
      | range(0; $a | length; 3)
      | {commit: {author: {name: $a[.]}, committer: {name: $a[. + 1]},
          message: $a[. + 2]}}]}' \
    --args "${@:3}"
}
bot='github-actions[bot]'
list_commit='chore: update TeX Live package list'

demote=$(line release edit "$tag" --prerelease --latest=false)
promote=$(line release edit "$tag" --prerelease=false --latest=true)
restore=$(line release edit "$tag" --prerelease=false --latest=false)
upload_errors=$(line release upload "$tag" "doc.pdf#$errors" --clobber)
edit_errors=$(line release edit "$tag" --notes "$warned")
create_errors=$(line release create "$tag" "doc.pdf#$errors" \
  --target "$SHA" --title "$title" --notes "$warned" --prerelease)

# expect_changes NAME LINE...: the calls that change something must equal
# LINEs, in order, and the last state must agree with the labels
expect_changes() {
  local settled
  grep -E '^release (create|upload|edit)' "$GH_LOG" > "$work/changes.log" \
    || true
  mv "$work/changes.log" "$GH_LOG"
  expect_log "$@"
  settled=$(jq '.isPrerelease == any(.assets[]; .label // ""
    | endswith("(compiled with errors)"))' "$GH_STATE/release")
  [ "$settled" = true ] || fail "$1: the flag does not match the PDFs"
}

# A new release: a prerelease only for a PDF that compiled with errors
RELEASE=$(release false "") VIEW_FAILS=1 run_case prerelease-clean 0
expect_changes prerelease-clean "$create"
export WARNING="compiled with errors"
RELEASE=$(release true "$errors") VIEW_FAILS=1 run_case prerelease-errors 0
expect_changes prerelease-errors "$create_errors"
expect_output prerelease-errors "${outputs[@]}"
# Another job made it an ordinary release before the PDF was in it
RELEASE=$(release false "$errors") VIEW_FAILS=1 run_case create-cleared 0
expect_changes create-cleared "$create_errors" "$demote"

# A rebuild with errors turns a clean release into a prerelease, before the
# PDF with errors is in it
RELEASE=$(release false "$errors") run_case turns-bad 0
expect_changes turns-bad "$demote" "$upload_errors" "$edit_errors"
unset WARNING

# A clean rebuild clears it: "Latest" only where no commit followed this one,
# other than the workflow's own package list commits
export RELEASE
RELEASE=$(release true "")
COMPARE=$(compare identical 0) run_case turns-clean 0
grep -qF "compare/$SHA...refs/heads/main" "$GH_LOG" \
  || fail "turns-clean: did not compare with the branch"
expect_changes turns-clean "$upload" "$edit" "$promote"
COMPARE=$(compare ahead 1 "$bot" "$bot" "$list_commit") \
  run_case list-commit 0
expect_changes list-commit "$upload" "$edit" "$promote"
COMPARE=$(compare ahead 2 "$bot" "$bot" "$list_commit" me me "docs: x") \
  run_case turns-clean-old 0
expect_changes turns-clean-old "$upload" "$edit" "$restore"
COMPARE=$(compare ahead 1 "$bot" me "$list_commit") \
  run_case rebased-list-commit 0
expect_changes rebased-list-commit "$upload" "$edit" "$restore"
COMPARE=$(compare diverged 0) run_case rewritten-branch 0
expect_changes rewritten-branch "$upload" "$edit" "$restore"

# If the branch cannot be looked up, the job fails, still a prerelease
run_case lookup-failure 1
[ "$(jq .isPrerelease "$GH_STATE/release")" = true ] \
  || fail "lookup-failure: cleared the prerelease"
expect_output lookup-failure

# Another job adds a PDF with errors while this one clears the prerelease
THEN=$(release true "" "$other") COMPARE=$(compare identical 0) \
  run_case concurrent-errors 0
expect_changes concurrent-errors "$upload" "$edit" "$promote" "$demote"

# Another job replaces the last PDF with errors while this one, having seen
# its label, makes the release a prerelease
RELEASE=$(release false "" "$other")
THEN=$(release false "" "") COMPARE=$(compare identical 0) \
  run_case concurrent-clean 0
expect_changes concurrent-clean "$upload" "$edit" "$demote" "$promote"

# Another document in the release still has errors, so it stays a prerelease
RELEASE=$(release true "" "$other")
run_case other-document 0
expect_changes other-document "$upload" "$edit"

# A clean release that is rebuilt clean keeps its flags
RELEASE='{"isPrerelease": false, "assets": [{"label": null}]}'
run_case stays-clean 0
expect_changes stays-clean "$upload" "$edit"

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "publish-release.sh: all checks passed"
