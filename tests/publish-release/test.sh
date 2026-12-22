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
    # The queries of update_clean, on state the scenario sets
    case "$*" in
      *isPrerelease*) echo "${IS_PRERELEASE:-false}"; exit ;;
      *assets*)
        # The second query reads ASSETS_LATER, if the scenario sets it
        [ ! -e "$GH_STATE/assets" ] || ASSETS=${ASSETS_LATER:-$ASSETS}
        touch "$GH_STATE/assets"
        for arg; do :; done
        jq -r "{assets: .} | $arg" <<< "${ASSETS:-[]}"
        exit
        ;;
    esac
    n=$(cat "$GH_STATE/views" 2> /dev/null || echo 0)
    echo $((n + 1)) > "$GH_STATE/views"
    [ "$n" -ge "${VIEW_FAILS:-0}" ]
    ;;
  "release create")
    [ -z "${CREATE_FAILS:-}" ]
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

# prerelease_on_errors
export PRERELEASE_ON_ERRORS=true
errors='doc.pdf (compiled with errors)'
other='[{"label": ""}, {"label": "b.pdf (compiled with errors)"}]'
labels=$(line release view "$tag" --json assets --jq \
  'any(.assets[]; .label // "" | endswith(" (compiled with errors)"))')
queries="$(line release view "$tag" --json isPrerelease --jq .isPrerelease)
$labels"
demote=$(line release edit "$tag" --prerelease --latest=false)
# What GitHub's compare API answers: compare STATUS AHEAD_BY [AUTHOR MESSAGE]...
compare() {
  jq -n --arg status "$1" --argjson ahead "$2" '{status: $status,
    ahead_by: $ahead, commits: [$ARGS.positional as $a
      | range(0; $a | length; 2)
      | {commit: {author: {name: $a[.]}, message: $a[. + 1]}}]}' \
    --args "${@:3}"
}
bot='github-actions[bot]'
list_commit='chore: update TeX Live package list'

# A new release: a prerelease only for a PDF that compiled with errors
VIEW_FAILS=1 run_case prerelease-clean 0
expect_log prerelease-clean "$view" "$create"
WARNING="compiled with errors" VIEW_FAILS=1 run_case prerelease-errors 0
expect_log prerelease-errors "$view" "$(line release create "$tag" \
  "doc.pdf#$errors" --target "$SHA" --title "$title" --notes "$warned" \
  --prerelease)"
expect_output prerelease-errors "${outputs[@]}"

# A rebuild with errors turns a clean release into a prerelease, before the
# PDF with errors is in it
WARNING="compiled with errors" run_case turns-bad 0
expect_log turns-bad "$view" "$demote" \
  "$(line release upload "$tag" "doc.pdf#$errors" --clobber)" \
  "$(line release edit "$tag" --notes "$warned" --prerelease --latest=false)"

# expect_cleared NAME LATEST LINE...: a clean rebuild made the release an
# ordinary one, with --latest=LATEST, then made the calls LINEs
expect_cleared() {
  if ! grep -qF "compare/$SHA...refs/heads/main" "$GH_LOG"; then
    fail "$1: did not compare with the branch"
  fi
  # That call spans lines, so it is left out of the comparison
  grep '^release' "$GH_LOG" > "$work/releases.log"
  mv "$work/releases.log" "$GH_LOG"
  expect_log "$1" "$view" "$upload" "$queries" \
    "$(line release edit "$tag" --notes "$notes" --prerelease=false \
      "--latest=$2")" "$labels" "${@:3}"
}

# A clean rebuild clears it: "Latest" only where no commit followed this one,
# other than the workflow's own package list commits
export IS_PRERELEASE=true
clean='[{"label": ""}]'
ASSETS=$clean COMPARE=$(compare identical 0) run_case turns-clean 0
expect_cleared turns-clean true
ASSETS=$clean COMPARE=$(compare ahead 1 "$bot" "$list_commit") \
  run_case list-commit 0
expect_cleared list-commit true
ASSETS=$clean COMPARE=$(compare ahead 2 "$bot" "$list_commit" me "docs: x") \
  run_case turns-clean-old 0
expect_cleared turns-clean-old false
ASSETS=$clean COMPARE=$(compare ahead 1 me "$list_commit") \
  run_case someone-elses-commit 0
expect_cleared someone-elses-commit false
ASSETS=$clean COMPARE=$(compare diverged 0) run_case rewritten-branch 0
expect_cleared rewritten-branch false

# Another job adds a PDF with errors while this one clears the prerelease
ASSETS=$clean ASSETS_LATER=$other COMPARE=$(compare identical 0) \
  run_case concurrent-errors 0
expect_cleared concurrent-errors true "$demote"

# If the branch cannot be looked up, the job fails and changes no flags
ASSETS=$clean run_case lookup-failure 1
if grep -q '^release edit' "$GH_LOG"; then
  fail "lookup-failure: edited the release"
fi
expect_output lookup-failure
unset IS_PRERELEASE

# Another document in the release still has errors, so it stays a prerelease
IS_PRERELEASE=true ASSETS=$other run_case other-document 0
expect_log other-document "$view" "$upload" "$queries" \
  "$(line release edit "$tag" --notes "$notes" --prerelease --latest=false)"

# A clean release that is rebuilt clean keeps its flags
ASSETS='[{"label": null}]' run_case stays-clean 0
expect_log stays-clean "$view" "$upload" "$queries" "$edit"

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "publish-release.sh: all checks passed"
