#!/usr/bin/env bash
# Runs scripts/publish-release.sh against a stub gh that records its calls and
# keeps one release: a new release, a rebuild of an existing one, the create
# race, the prerelease flag and the title. Run from anywhere; needs only bash,
# git and jq.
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
# argument boundaries show. It keeps the release in $GH_STATE/release, as gh
# prints it with --json, and that file is missing while there is none. Set in
# a scenario:
#   CREATE_FAILS  `create` fails
#   TITLE_FAILS   `view` or `edit` of the title fails
#   THEN          another job leaves this release after the first call that
#                 matches THEN_ON (by default the query of settle_flags)
#   OTHER         another job publishes this root file, start to finish, at
#                 point OTHER_AT: before a call, or halfway through an upload
mkdir "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%q ' "$@" >> "$GH_LOG"
echo >> "$GH_LOG"
state="$GH_STATE/release"

# change FILTER [ARG]...: runs a jq filter on the release
change() {
  jq -c "$1" "$state" "${@:2}" > "$state.new"
  mv "$state.new" "$state"
}

point() {
  [ -n "${OTHER:-}" ] || return 0
  local n
  n=$(($(cat "$GH_STATE/points" 2> /dev/null || echo 0) + 1))
  echo "$n" > "$GH_STATE/points"
  [ "$n" = "$OTHER_AT" ] || return 0
  ROOT_FILE=$OTHER OTHER='' GH_LOG="$GH_LOG.other" \
    GITHUB_OUTPUT=/dev/null "$SCRIPT" > "$GH_STATE/other.log" 2>&1 \
    || echo "$?" > "$GH_STATE/other-failed"
}

# remove and add FILE[#LABEL]: GitHub changes characters in the names of
# attached files, as gh does here to find the one that --clobber replaces
asset_name() {
  local name=${1%%#*}
  sed -E 's/[^A-Za-z0-9_+@-]+/./g; s/^\.+|\.+$//g' <<< "$name"
}
remove() {
  change '.assets |= map(select(.name != $name))' \
    --arg name "$(asset_name "$1")"
}
add() {
  local label=
  [[ $1 != *#* ]] || label=${1#*#}
  change '.assets += [{name: $name, label: $label, state: "uploaded"}]' \
    --arg name "$(asset_name "$1")" --arg label "$label"
}

# option NAME ARG...: prints the value that follows NAME
option() {
  local name=$1
  shift
  while [ "$#" -gt 1 ]; do
    if [ "$1" = "$name" ]; then
      printf '%s\n' "$2"
      return
    fi
    shift
  done
}

point
case "$1 $2" in
  "release view")
    [ -e "$state" ] || exit 1
    case "$*" in
      *isPrerelease*) jq -r "$(option --jq "$@")" "$state" ;;
      *"--json name,assets"*)
        [ "${TITLE_FAILS:-}" != view ] || exit 1
        jq -c '{name, assets}' "$state"
        ;;
    esac
    ;;
  "release create")
    [ -z "${CREATE_FAILS:-}" ] && [ ! -e "$state" ] || exit 1
    [[ " $* " == *" --prerelease "* ]] && flag=true || flag=false
    jq -cn --arg name "$(option --title "$@")" --argjson flag "$flag" \
      '{name: $name, isPrerelease: $flag, assets: []}' > "$state"
    add "$4"
    ;;
  "release upload")
    remove "$4"
    point
    # Two jobs can upload one name at once; the later one replaces it
    remove "$4"
    add "$4"
    ;;
  "release edit")
    name=$(option --title "$@")
    if [ -n "$name" ]; then
      [ "${TITLE_FAILS:-}" != edit ] || exit 1
      change '.name = $name' --arg name "$name"
    fi
    for arg; do
      case $arg in
        --prerelease) change '.isPrerelease = true' ;;
        --prerelease=false) change '.isPrerelease = false' ;;
      esac
    done
    ;;
  "api repos/"*)
    [ -n "${COMPARE:-}" ] || exit 1
    jq -r "$(option --jq "$@")" <<< "$COMPARE"
    ;;
esac
if [ -n "${THEN:-}" ] && [[ "$*" == *"${THEN_ON:-isPrerelease}"* ]] \
  && [ ! -e "$GH_STATE/then" ]; then
  touch "$GH_STATE/then"
  echo "$THEN" > "$state"
fi
STUB
chmod +x "$work/bin/gh"

export PATH="$work/bin:$PATH"
export ROOT_FILE=doc.tex
export GITHUB_SERVER_URL=https://github.com
export GITHUB_REPOSITORY=owner/repo
export GITHUB_REF_NAME=main
export TEXLIVE="TeX Live 2026"
export SCRIPT=$script
export GH_LOG="$work/gh.log"
export GH_STATE="$work/state"
export GITHUB_OUTPUT="$work/output"

failures=0
fail() {
  echo "FAIL: $*"
  failures=$((failures + 1))
}

# run_case NAME EXPECTED_STATUS: runs the script with the scenario's env, on
# the release in RELEASE or, when that is empty, on none
run_case() {
  rm -rf "$GH_STATE"
  mkdir "$GH_STATE"
  [ -z "${RELEASE:-}" ] || echo "$RELEASE" > "$GH_STATE/release"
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
build="Build $short (2024-03-05)"
title="doc: $build"
view=$(line release view "$tag")
create=$(line release create "$tag" doc.pdf --target "$SHA" \
  --title "$title" --notes "$notes")
read_title=$(line release view "$tag" --json name,assets)
upload=$(line release upload "$tag" doc.pdf --clobber)
edit=$(line release edit "$tag" --notes "$notes")
outputs=("release_tag=$tag"
  "release_url=https://github.com/owner/repo/releases/tag/$tag")

# release PRERELEASE [NAME LABEL]...: a release with these documents, whose
# title names them in the order given
release() {
  jq -cn --argjson prerelease "$1" --arg build "$build" '
    [$ARGS.positional as $a | range(0; $a | length; 2)
      | {name: $a[.], label: $a[. + 1]}]
    | {name: "\(map(.name) | join(", ")): \($build)",
      isPrerelease: $prerelease,
      assets: map({name: "\(.name).pdf", label, state: "uploaded"})}' \
    --args "${@:2}"
}

# New release: no release yet, so create it and do not update
run_case create 0
expect_log create "$view" "$create" "$read_title"
expect_output create "${outputs[@]}"

# Rebuild of the same commit: replace the PDF and the notes, create nothing
RELEASE=$(release false doc "") run_case update 0
expect_log update "$view" "$upload" "$edit" "$read_title"
expect_output update "${outputs[@]}"

# A warning is added to the notes
WARNING="compiled with errors" run_case warning 0
warned="$notes"$'\n\n'"⚠️ compiled with errors"
expect_log warning "$view" "$(line release create "$tag" doc.pdf \
  --target "$SHA" --title "$title" --notes "$warned")" "$read_title"
expect_output warning "${outputs[@]}"

# Create race: another run created the release between our view and create,
# so create fails, the second view finds it, and the script updates it
OTHER=doc.tex OTHER_AT=2 run_case race 0
expect_log race "$view" "$create" "$view" "$upload" "$edit" "$read_title"
expect_output race "${outputs[@]}"

# Create fails and the release still does not exist: a real failure
CREATE_FAILS=1 run_case create-failure 1
expect_log create-failure "$view" "$create" "$view"
# A failed publish names no release
expect_output create-failure

# prerelease_on_errors. RELEASE is the release before this job runs, and THEN
# what another job makes of it after this one first looks.
export PRERELEASE_ON_ERRORS=true
errors='doc.pdf (compiled with errors)'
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
run_case prerelease-clean 0
expect_changes prerelease-clean "$create"
export WARNING="compiled with errors"
run_case prerelease-errors 0
expect_changes prerelease-errors "$create_errors"
expect_output prerelease-errors "${outputs[@]}"
# Another job made it an ordinary release before the PDF was in it
THEN=$(release false doc "$errors") THEN_ON="release create" \
  run_case create-cleared 0
expect_changes create-cleared "$create_errors" "$demote"

# A rebuild with errors turns a clean release into a prerelease, before the
# PDF with errors is in it
RELEASE=$(release false doc "") run_case turns-bad 0
expect_changes turns-bad "$demote" "$upload_errors" "$edit_errors"
unset WARNING

# A clean rebuild clears it: "Latest" only where no commit followed this one,
# other than the workflow's own package list commits
export RELEASE
RELEASE=$(release true doc "$errors")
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
THEN=$(release true b "$other" doc "") COMPARE=$(compare identical 0) \
  run_case concurrent-errors 0
expect_changes concurrent-errors "$upload" "$edit" "$promote" "$demote"

# Another job replaces the last PDF with errors while this one, having seen
# its label, makes the release a prerelease
RELEASE=$(release false b "$other" doc "")
THEN=$(release false b "" doc "") COMPARE=$(compare identical 0) \
  run_case concurrent-clean 0
expect_changes concurrent-clean "$upload" "$edit" "$demote" "$promote"

# Another document in the release still has errors, so it stays a prerelease
RELEASE=$(release true b "$other" doc "")
run_case other-document 0
expect_changes other-document "$upload" "$edit"

# A clean release that is rebuilt clean keeps its flags
RELEASE=$(release false b "" doc "" | jq -c '.assets[].label = null')
run_case stays-clean 0
expect_changes stays-clean "$upload" "$edit"

# Titles. Without prerelease_on_errors, except where a case sets it.
unset PRERELEASE_ON_ERRORS RELEASE

# expect_title NAME TITLE: the release must have this title in the end
expect_title() {
  local got
  got=$(jq -r .name "$GH_STATE/release")
  [ "$got" = "$2" ] || fail "$1: the title is '$got', expected '$2'"
}
# publish NAME ROOT_FILE...: one job after another publishes these to one new
# release
publish() {
  local name=$1 root state=
  shift
  for root; do
    RELEASE=$state ROOT_FILE=$root run_case "$name" 0
    state=$(cat "$GH_STATE/release")
  done
}

# The names are listed in one order, whichever job published last; from five
# on, the first three and a count
publish one cv/cv.tex
expect_title one "cv: $build"
publish two letter.tex cv.tex
expect_title two "cv, letter: $build"
publish two-other-order cv.tex letter.tex
expect_title two-other-order "cv, letter: $build"
publish four Talk.tex letter.tex cv.tex cover.tex
expect_title four "cover, cv, letter, Talk: $build"
publish five talk.tex letter.tex cv.tex cover.tex notes.tex
expect_title five "cover, cv, letter and 2 more: $build"
publish seven a.tex talk.tex letter.tex cv.tex cover.tex notes.tex z.tex
expect_title seven "a, cover, cv and 4 more: $build"

# A rebuild of the same commit changes nothing, also with a count
RELEASE=$(cat "$GH_STATE/release") ROOT_FILE=notes.tex run_case rebuild 0
expect_title rebuild "a, cover, cv and 4 more: $build"
! grep -q -e --title "$GH_LOG" || fail "rebuild: set the title again"

# with_title TITLE: a release of cv and doc that has this title
with_title() {
  release false cv "" doc "" | jq -c --arg name "$1" '.name = $name'
}
# A release from before titles had names gains them on a rebuild
RELEASE=$(with_title "$build") run_case old-title 0
expect_title old-title "cv, doc: $build"

# A PDF that compiled with errors counts, and the flag is still settled
RELEASE=$(release false cv "") WARNING="compiled with errors" \
  PRERELEASE_ON_ERRORS=true run_case errors 0
expect_title errors "cv, doc: $build"
[ "$(jq .isPrerelease "$GH_STATE/release")" = true ] \
  || fail "errors: not a prerelease"

# A title that someone edited stays, however close to the workflow's own
for edited in "Submitted version" "" "Submitted: $build" \
  "Submitted, cv: $build" "doc, cv: $build" "cv and 4 more: $build" \
  "cv, $build" "cv: $build, final" "cv: Build $short (2024-03-06)" \
  "cv: Build 0000000 (2024-03-05)"; do
  RELEASE=$(with_title "$edited") run_case "edited '$edited'" 0
  expect_title "edited '$edited'" "$edited"
done

# Only PDFs are named, and not one that another job is still uploading
RELEASE=$(release false cv "" | jq -c '.assets += [
  {name: "data.zip", label: "", state: "uploaded"},
  {name: "letter.pdf", label: "", state: "starter"}]') \
  run_case other-files 0
expect_title other-files "cv, doc: $build"

# Names that are odd in a shell, a regular expression or a list. The title
# has the attached name, in which GitHub changes some characters.
while IFS='|' read -r name attached; do
  publish "odd name '$name'" "$name.tex" doc.tex
  expect_title "odd name '$name'" "$attached, doc: $build"
  publish "odd name '$name' last" doc.tex "$name.tex"
  expect_title "odd name '$name' last" "$attached, doc: $build"
done <<'NAMES'
a cv|a.cv
a, b and 4 more|a.b.and.4.more
a'b"c|a.b.c
a.*[b]$(c)\d|a.b.c.d
a+b@c_d-e|a+b@c_d-e
NAMES

# A title that cannot be read or changed only warns, and the rest goes on
for step in view edit; do
  RELEASE=$(with_title "$build") TITLE_FAILS=$step \
    WARNING="compiled with errors" PRERELEASE_ON_ERRORS=true \
    run_case "title $step fails" 0
  expect_title "title $step fails" "$build"
  expect_output "title $step fails" "${outputs[@]}"
  grep -q '^::warning title=Release title not updated::' "$work/out.log" \
    || fail "title $step fails: no warning"
  [ "$(jq .isPrerelease "$GH_STATE/release")" = true ] \
    || fail "title $step fails: not a prerelease"
done

# Two jobs at once: the second publishes at every point of the first in turn,
# until there is none left. interleave NAME TITLE: with doc.tex as the first
# job and letter.tex as the second, the release must end with TITLE.
interleave() {
  local name=$1 want=$2 at=0 got
  while :; do
    at=$((at + 1))
    OTHER=letter.tex OTHER_AT=$at run_case "$name $at" 0
    [ -e "$GH_STATE/other.log" ] || break
    [ ! -e "$GH_STATE/other-failed" ] || fail "$name $at: other job failed"
    expect_title "$name $at" "$want"
    got=$(jq -r '[.assets[].name] | sort | join(" ")' "$GH_STATE/release")
    [[ " $got " == *" doc.pdf letter.pdf "* ]] \
      || fail "$name $at: attached are $got"
  done
  [ "$at" -gt 3 ] || fail "$name: the other job ran at $((at - 1)) points"
}
interleave at-once-new "doc, letter: $build"
RELEASE=$(release false cv "") \
  interleave at-once-added "cv, doc, letter: $build"
RELEASE=$(release false doc "" letter "") \
  interleave at-once-rebuilt "doc, letter: $build"
RELEASE=$(release false a "" b "" c "") \
  interleave at-once-count "a, b, c and 2 more: $build"

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "publish-release.sh: all checks passed"
