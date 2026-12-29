#!/usr/bin/env bash
# Runs scripts/publish-release.sh against a stub gh that records its calls and
# keeps the releases: a new release, a rebuild of an existing one, the create
# race, the prerelease flag, "Latest" and the title. Run from anywhere; needs
# only bash, git and jq.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
script="$repo_root/scripts/publish-release.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# A repository with two commits, for the script's git log. SHA is the first.
git init -q "$work/repo"
cd "$work/repo"
export GIT_COMMITTER_DATE=2024-03-05T12:00:00Z
commit() {
  git -c user.name=t -c user.email=t@example.com \
    commit -q --allow-empty -m "$1"
  git rev-parse HEAD
}
export SHA
SHA=$(commit init)
next=$(commit next)
short=${SHA::7}
tag="build-$short"
touch doc.pdf

# The stub logs each call as one line, each argument quoted with printf %q so
# argument boundaries show. It keeps the release of MAIN_TAG in
# $GH_STATE/release, as gh prints it with --json, and that file is missing
# while there is none. The release of any other tag is in release.TAG, and the
# tag of the latest one in $GH_STATE/latest. latest.log has each tag that was
# the latest in turn, with "(errors)" where it held a PDF with errors.
#
# When the latest release stops being an ordinary one, it makes the one with
# the highest tag the latest, as GitHub did in a live test: not the newest.
#
# Set in a scenario:
#   CREATE_FAILS  `create` fails
#   DRAFT         another job is still uploading to a draft with this tag, which
#                 only `gh release` commands find
#   LATEST_FAILS  `edit --latest=true` fails
#   TITLE_FAILS   `view` or `edit` of the title fails
#   THEN          another job leaves this release after the first call that
#                 matches THEN_ON (by default the query of settle_flags)
#   OTHER         another job publishes this root file, start to finish, at
#                 point OTHER_AT: before a call, or halfway through an upload.
#                 OTHER_SHA and OTHER_WARNING replace SHA and WARNING for it
#   OTHER_DELETES someone deletes this tag's release at that point instead
#   OTHER_LATEST  someone publishes this tag as the latest at that point
#   BRANCH        the commits of the branch, newest first (by default SHA)
#   LOOKUP_FAILS  the API answers this path with an error: latest, releases,
#                 commits or compare
mkdir "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%q ' "$@" >> "$GH_LOG"
echo >> "$GH_LOG"

# file TAG: where the release is kept
file() {
  if [ "$1" = "$MAIN_TAG" ]; then
    echo "$GH_STATE/release"
  else
    echo "$GH_STATE/release.$1"
  fi
}
# all: every release, as the API lists them
all() {
  local paths=("$GH_STATE"/release*)
  [ -e "${paths[0]}" ] || paths=(/dev/null)
  jq -cn --arg main "$MAIN_TAG" '[inputs
    | (input_filename | capture("/release(\\.(?<tag>[^/]*))?$").tag) as $tag
    | {tag_name: ($tag // $main), draft: false, prerelease: .isPrerelease,
      author: {login: "github-actions[bot]"}} + .]' "${paths[@]}"
}
# set_latest [TAG]: makes TAG the latest, or without it chooses another one
# if the latest no longer can be
set_latest() {
  local old new errors
  old=$(cat "$GH_STATE/latest" 2> /dev/null || true)
  read -r new errors < <(all | jq -r --arg want "${1:-$old}" '
    map(select(.prerelease or .draft | not))
    | (map(select(.tag_name == $want))[0] // max_by(.tag_name))
    | if . == null then "none" else "\(.tag_name) \(any(.assets[]; .label // ""
        | endswith("(compiled with errors)")) | if . then "(errors)" else ""
        end)" end')
  [ "$new" != none ] || new=
  echo "$new" > "$GH_STATE/latest"
  new+=${errors:+ $errors}
  [ "$new" = "$(tail -n 1 "$GH_STATE/latest.log" 2> /dev/null)" ] \
    || echo "$new" >> "$GH_STATE/latest.log"
}
state=
[ "$1" != release ] || state=$(file "$3")

# change FILTER [ARG]...: runs a jq filter on the release
change() {
  jq -c "$1" "$state" "${@:2}" > "$state.new"
  mv "$state.new" "$state"
}

point() {
  [ -n "${OTHER:-}${OTHER_DELETES:-}${OTHER_LATEST:-}" ] || return 0
  local n
  n=$(($(cat "$GH_STATE/points" 2> /dev/null || echo 0) + 1))
  echo "$n" > "$GH_STATE/points"
  [ "$n" = "$OTHER_AT" ] || return 0
  echo "$*" > "$GH_STATE/other-before"
  if [ -n "${OTHER_DELETES:-}" ]; then
    touch "$GH_STATE/other.log"
    rm -f "$(file "$OTHER_DELETES")"
    set_latest
    return
  elif [ -n "${OTHER_LATEST:-}" ]; then
    touch "$GH_STATE/other.log"
    echo '{"isPrerelease": false, "assets": [], "author": {"login": "me"}}' \
      > "$(file "$OTHER_LATEST")"
    set_latest "$OTHER_LATEST"
    return
  fi
  ROOT_FILE=$OTHER OTHER='' GH_LOG="$GH_LOG.other" \
    SHA=${OTHER_SHA:-$SHA} WARNING=${OTHER_WARNING-${WARNING:-}} \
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

# answer NAME: the JSON on stdin, through --jq, unless the lookup fails. gh
# prints the body of a failed answer as well.
answer() {
  if [ "${LOOKUP_FAILS:-}" = "$1" ]; then
    echo '{"message": "Bad Gateway"}'
    echo "gh: Bad Gateway (HTTP 502)" >&2
    exit 1
  fi
  jq -r "$(option --jq "${args[@]}")"
}
args=("$@")
branch=${BRANCH:-$MAIN_SHA}
# position SHA_START: where a commit is on the branch, 0 for the newest
position() {
  tr ' ' '\n' <<< "$branch" | grep -n "^$1" | cut -d: -f1
}
on_branch() {
  [[ " $branch" == *" $1"* ]]
}

point "$@"
case "$*" in
  "api repos/$GITHUB_REPOSITORY/releases/latest "*)
    latest=$(cat "$GH_STATE/latest" 2> /dev/null || true)
    if [ -z "$latest" ] && [ "${LOOKUP_FAILS:-}" != latest ]; then
      echo '{"message": "Not Found"}'
      echo "gh: Not Found (HTTP 404)" >&2
      exit 1
    fi
    all | jq --arg tag "$latest" '.[] | select(.tag_name == $tag)' \
      | answer latest
    exit
    ;;
  "api repos/$GITHUB_REPOSITORY/releases/tags/"*)
    # Only published releases, unlike `gh release view`
    [ -e "$(file "${2##*/}")" ] || exit 1
    exit
    ;;
  "api --paginate repos/$GITHUB_REPOSITORY/releases?per_page=100 "*)
    all | answer releases
    exit
    ;;
  "api -X GET repos/$GITHUB_REPOSITORY/commits "*)
    [[ " $* " == *" sha=refs/heads/$GITHUB_REF_NAME "* ]] || exit 1
    page=$(grep -o ' page=[0-9]*' <<< " $*" | cut -d= -f2)
    tr ' ' '\n' <<< "$branch" | jq -R '{sha: .}' \
      | jq -s --argjson page "$page" '.[($page - 1) * 100:$page * 100]' \
      | answer commits
    exit
    ;;
  "api repos/$GITHUB_REPOSITORY/compare/$SHA...refs/tags/build-"*)
    head=${2##*build-}
    if ! on_branch "$SHA" || ! on_branch "$head"; then
      echo '{"status": "diverged"}' | answer compare
      exit
    fi
    jq -n --argjson base "$(position "$SHA")" \
      --argjson head "$(position "$head")" '{status:
        (if $head < $base then "ahead" elif $head == $base then "identical"
        else "behind" end)}' | answer compare
    exit
    ;;
  "api repos/$GITHUB_REPOSITORY/compare/$SHA...refs/heads/"*)
    # COMPARE is the answer for SHA's own job; the rest goes by the branch
    if [ -z "${COMPARE:-}" ] && ! on_branch "$SHA"; then
      COMPARE='{"status": "diverged", "ahead_by": 1, "commits": []}'
    elif [ -z "${COMPARE:-}" ] && [ -n "${BRANCH:-}" ]; then
      ahead=$(($(position "$SHA") - 1))
      COMPARE=$(jq -n --argjson ahead "$ahead" '{ahead_by: $ahead,
        status: (if $ahead == 0 then "identical" else "ahead" end),
        commits: [range($ahead) | {commit: {author: {name: "me"},
          committer: {name: "me"}, message: "docs: x"}}]}')
    fi
    ;;
esac
case "$1 $2" in
  "release view")
    [ -e "$state" ] || [ -z "${DRAFT:-}" ] || exit 0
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
      --arg notes "$(option --notes "$@")" '{name: $name, body: $notes,
        isPrerelease: $flag, assets: []}' > "$state"
    add "$4"
    # A new ordinary release becomes the latest by default
    if [ "$flag" = true ] || [[ " $* " == *" --latest=false "* ]]; then
      set_latest
    else
      set_latest "$3"
    fi
    ;;
  "release upload")
    remove "$4"
    point halfway
    # Two jobs can upload one name at once; the later one replaces it
    remove "$4"
    add "$4"
    ;;
  "release edit")
    [ -e "$state" ] || exit 1
    name=$(option --title "$@")
    if [ -n "$name" ]; then
      [ "${TITLE_FAILS:-}" != edit ] || exit 1
      change '.name = $name' --arg name "$name"
    fi
    notes=$(option --notes "$@")
    [ -z "$notes" ] || change '.body = $notes' --arg notes "$notes"
    for arg; do
      case $arg in
        --prerelease) change '.isPrerelease = true' ;;
        --prerelease=false) change '.isPrerelease = false' ;;
      esac
    done
    if [[ " $* " == *" --latest=true "* ]]; then
      [ -z "${LATEST_FAILS:-}" ] || exit 1
      # GitHub refuses a prerelease
      [ "$(jq .isPrerelease "$state")" = false ] || exit 1
      set_latest "$3"
    fi
    ;;
  "api repos/"*)
    [ -n "${COMPARE:-}" ] || exit 1
    jq -r "$(option --jq "$@")" <<< "$COMPARE"
    ;;
esac
if [ -n "${THEN:-}" ] && [[ "$*" == *"${THEN_ON:-isPrerelease}"* ]] \
  && [ ! -e "$GH_STATE/then" ]; then
  touch "$GH_STATE/then"
  echo "$THEN" > "$GH_STATE/release"
fi
case "$1 $2" in
  "release init" | "release edit" | "release upload") set_latest ;;
esac
STUB
chmod +x "$work/bin/gh"

export PATH="$work/bin:$PATH"
export ROOT_FILE=doc.tex
export GITHUB_SERVER_URL=https://github.com
export GITHUB_REPOSITORY=owner/repo
export GITHUB_REF_NAME=main
export TEXLIVE="TeX Live 2026"
export SCRIPT=$script MAIN_TAG=$tag MAIN_SHA=$SHA
export GH_LOG="$work/gh.log"
export GH_STATE="$work/state"
export GITHUB_OUTPUT="$work/output"

failures=0
fail() {
  echo "FAIL: $*"
  failures=$((failures + 1))
}

# run_case NAME EXPECTED_STATUS: runs the script with the scenario's env, on
# the release in RELEASE or, when that is empty, on none. OTHERS has the
# releases of other commits, one a line, with their tag. The latest one is
# LATEST, by default the script's own if that is an ordinary release.
run_case() {
  rm -rf "$GH_STATE"
  mkdir "$GH_STATE"
  [ -z "${RELEASE:-}" ] || echo "$RELEASE" > "$GH_STATE/release"
  local other_release
  while read -r other_release; do
    [ -z "$other_release" ] || echo "$other_release" \
      > "$GH_STATE/release.$(jq -r .tag_name <<< "$other_release")"
  done <<< "${OTHERS:-}"
  echo "${LATEST-$tag}" > "$GH_STATE/latest"
  # Not a real command: the stub chooses another if LATEST cannot be it
  OTHER='' OTHER_DELETES='' OTHER_LATEST='' THEN='' gh release init "$tag"
  : > "$GH_LOG"
  : > "$GITHUB_OUTPUT"
  status=0
  "$script" > "$work/out.log" 2>&1 || status=$?
  if [ "$status" != "$2" ]; then
    fail "$1: exit status $status, expected $2"
    cat "$work/out.log"
  fi
}

# expect_log NAME LINE...: the recorded calls must equal LINEs, in order. The
# filter of an API call is left out.
expect_log() {
  local name=$1
  shift
  sed -i '/^api /s/ --jq .*/ /' "$GH_LOG"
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
view=$(line api "repos/owner/repo/releases/tags/$tag")
create=$(line release create "$tag" doc.pdf --target "$SHA" \
  --title "$title" --notes "$notes")
latest=$(line api repos/owner/repo/releases/latest)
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
expect_log create "$view" "$latest" "$create" "$read_title"
expect_output create "${outputs[@]}"

# Rebuild of the same commit: replace the PDF and the notes, create nothing
RELEASE=$(release false doc "") run_case update 0
expect_log update "$view" "$upload" "$edit" "$read_title"
expect_output update "${outputs[@]}"

# A warning is added to the notes
WARNING="compiled with errors" run_case warning 0
warned="$notes"$'\n\n'"⚠️ compiled with errors"
expect_log warning "$view" "$latest" "$(line release create "$tag" doc.pdf \
  --target "$SHA" --title "$title" --notes "$warned")" "$read_title"
expect_output warning "${outputs[@]}"

# Create race: another run created the release between our view and create,
# so create fails, the second view finds it, and the script updates it
OTHER=doc.tex OTHER_AT=3 run_case race 0
expect_log race "$view" "$latest" "$create" "$view" "$upload" "$edit" \
  "$read_title"
expect_output race "${outputs[@]}"

# Another job's release is still a draft: this job makes its own, and never
# changes that one
DRAFT=1 run_case other-draft 0
expect_log other-draft "$view" "$latest" "$create" "$read_title"
expect_output other-draft "${outputs[@]}"

# Create fails and the release still does not exist: a real failure
CREATE_FAILS=1 run_case create-failure 1
expect_log create-failure "$view" "$latest" "$create" "$view"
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

# "Latest". SHA's release holds the documents doc and cv, and is the latest
# unless a case says otherwise. Three older builds are clean, and the oldest
# has the highest tag, which is the one GitHub would choose.
older=(1111111 7777777 fffffff)
export BRANCH="$SHA ${older[*]/%/000}"
# build COMMIT PRERELEASE [NAME LABEL]...: a release of another commit
build() {
  release "${@:2}" | jq -c --arg tag "build-${1::7}" '. + {tag_name: $tag}'
}
clean=$(for sha in "${older[@]}"; do build "$sha" false doc "" cv ""; done)
export OTHERS=$clean
RELEASE=$(release false doc "" cv "")

# make_latest TAG: the call that makes it the latest
make_latest() {
  line release edit "$1" --latest=true
}
# expect_latest NAME TAG...: these releases were the latest in turn, and none
# of them while it held a PDF with errors
expect_latest() {
  local name=$1 got want
  shift
  got=$(cat "$GH_STATE/latest.log")
  want=$(printf '%s\n' "$@")
  [ "$got" = "$want" ] \
    || fail "$name: latest in turn: ${got//$'\n'/, }; expected: $*"
}

# A rebuild with errors: the newest clean build becomes the latest, with none
# in between, and only then is this release a prerelease
export WARNING="compiled with errors"
run_case hands-over 0
expect_changes hands-over "$(make_latest build-1111111)" "$demote" \
  "$upload_errors" "$edit_errors"
expect_latest hands-over "$tag" build-1111111
# The same where the clean document published first and another has errors
ROOT_FILE=broken.tex run_case hands-over-other 0
expect_latest hands-over-other "$tag" build-1111111
# A person's release that is not the latest is not chosen, though it is newer
OTHERS="$clean
$(build "$next" false doc "" | jq -c '.tag_name = "v1.0"
  | .author.login = "me"')" BRANCH="$next $BRANCH" run_case person-older 0
expect_latest person-older "$tag" build-1111111

# Another release is the latest, by a person's choice: it stays
for other_latest in v1.0 build-7777777; do
  OTHERS="$clean
$(build "$next" false | jq -c '.tag_name = "v1.0"
  | .author.login = "me"')" LATEST=$other_latest \
    run_case "stays $other_latest" 0
  expect_changes "stays $other_latest" "$demote" "$upload_errors" \
    "$edit_errors"
  expect_latest "stays $other_latest" "$other_latest"
done

# No clean build at all: nothing becomes the latest
OTHERS=$(build 1111111 true doc "$errors") run_case none-clean 0
expect_changes none-clean "$demote" "$upload_errors" "$edit_errors"
expect_latest none-clean "$tag" ""

# Releases that must not be chosen, each of the newest commit
while IFS='|' read -r name filter; do
  OTHERS="$clean
$(build "$next" false doc "" | jq -c "$filter")" BRANCH="$next $BRANCH" \
    run_case "not $name" 0
  expect_latest "not $name" "$tag" build-1111111
done <<'FILTERS'
a prerelease|.isPrerelease = true
a draft|.draft = true
one of a person|.author.login = "me"
one without a PDF|.assets = [{name: "data.zip", state: "uploaded"}]
one still uploading|.assets[].state = "starter"
one with errors|.assets[].label = "doc.pdf (compiled with errors)"
one from before the option|.body = "Compiled.\n\n⚠️ Compiled with errors"
FILTERS
# Nor a build of a commit that is no longer on the branch
BRANCH="$SHA 7777777 fffffff" run_case rewritten 0
expect_latest rewritten "$tag" build-7777777

# The newest clean build is more than a page of commits back
BRANCH="$SHA $(printf '%07d ' {1..150})${older[*]}" OTHERS=$(
  build 1111111 false doc ""
  build fffffff false doc "") run_case second-page 0
[ "$(cat "$GH_STATE/latest")" = build-1111111 ] || fail "second-page: latest"

# A failed lookup only warns, and the PDF is published as before
for lookup in latest releases commits; do
  LOOKUP_FAILS=$lookup run_case "$lookup fails" 0
  expect_changes "$lookup fails" "$demote" "$upload_errors" "$edit_errors"
  expect_output "$lookup fails" "${outputs[@]}"
  grep -q '^::warning title=Latest release not checked::' "$work/out.log" \
    || fail "$lookup fails: no warning"
done

# expect_warning NAME COUNT: whether the run warned about "Latest"
expect_warning() {
  local got
  got=$(grep -c '^::warning title=Latest release not checked::' \
    "$work/out.log" || true)
  [ "$got" = "$2" ] || fail "$1: $got warnings, expected $2"
}
# More commits than it looks through: the newest clean build is not known
BRANCH="$SHA $(printf '%07d ' {1..1000})${older[*]}" run_case too-far 0
expect_warning too-far 1
# Every other build has errors and is from before the option, so GitHub makes
# one of them the latest
OTHERS=$(build 1111111 false doc "" \
  | jq -c '.body = "Compiled.\n\n⚠️ Compiled with errors"') \
  run_case only-old-errors 0
expect_latest only-old-errors "$tag" build-1111111
expect_warning only-old-errors 1
# The clean build could not be made the latest, and GitHub chose a person's
# release (its tag sorts last)
OTHERS="$clean
$(build "$next" false doc "" | jq -c '.tag_name = "v1.0"
  | .author.login = "me"')" LATEST_FAILS=1 run_case handover-fails 0
expect_latest handover-fails "$tag" v1.0
expect_warning handover-fails 1
# With no clean build to choose, that is right
OTHERS=$(jq -nc --argjson r "$(build "$next" false doc "")" \
  '$r | .tag_name = "v1.0" | .author.login = "me"') \
  run_case only-person 0
expect_latest only-person "$tag" v1.0
expect_warning only-person 0
unset WARNING

# A new release of an older commit does not take "Latest" from a newer build.
# Without prerelease_on_errors too.
late=$(line release create "$tag" doc.pdf --target "$SHA" \
  --title "$title" --notes "$notes" --latest=false)
newer=$(build "$next" false doc "")
for option in true false; do
  export PRERELEASE_ON_ERRORS=$option
  RELEASE='' OTHERS=$newer LATEST="build-${next::7}" BRANCH="$next $SHA" \
    run_case "late $option" 0
  expect_changes "late $option" "$late"
  expect_latest "late $option" "build-${next::7}"
  # Without errors in it, any other new release becomes the latest: after an
  # older build, a person's release, a newer build with errors (so not the
  # latest) or none, and after a failed lookup
  RELEASE='' LATEST=build-1111111 run_case "new $option" 0
  expect_changes "new $option" "$create"
  expect_latest "new $option" build-1111111 "$tag"
  RELEASE='' OTHERS=$(jq -c '.tag_name = "v1.0"' <<< "$newer") \
    LATEST=v1.0 BRANCH="$next $SHA" run_case "after person $option" 0
  expect_changes "after person $option" "$create"
  # A build of a commit that a force push took off the branch does not
  # replace one that is still on it, but the other way round it does
  RELEASE='' OTHERS=$newer LATEST="build-${next::7}" BRANCH="$next" \
    run_case "discarded $option" 0
  expect_changes "discarded $option" "$late"
  RELEASE='' OTHERS=$newer LATEST="build-${next::7}" BRANCH="$SHA" \
    run_case "after discarded $option" 0
  expect_changes "after discarded $option" "$create"
  RELEASE='' OTHERS="$clean
$(build "$next" true doc "$errors")" LATEST=build-1111111 \
    BRANCH="$next $BRANCH" run_case "after errors $option" 0
  expect_changes "after errors $option" "$create"
  for lookup in latest compare; do
    RELEASE='' OTHERS=$newer LATEST="build-${next::7}" \
      BRANCH="$next $SHA" LOOKUP_FAILS=$lookup \
      run_case "late $option, $lookup fails" 0
    expect_changes "late $option, $lookup fails" "$create"
    grep -q '^::warning title=Latest release not checked::' "$work/out.log" \
      || fail "late $option, $lookup fails: no warning"
  done
done
export PRERELEASE_ON_ERRORS=true

# Another job, or a person, at every point of this one in turn. meanwhile NAME
# TAG: the latest release must be TAG in the end, or this job's own if it is
# an ordinary one and TAG is "own".
meanwhile() {
  local name=$1 want at=0 got
  while :; do
    at=$((at + 1))
    OTHER_AT=$at run_case "$name $at" 0
    [ -e "$GH_STATE/other.log" ] || break
    [ ! -e "$GH_STATE/other-failed" ] || {
      fail "$name $at: other job failed"
      cat "$GH_STATE/other.log"
    }
    # GitHub has no way to set "Latest" only if it is still a certain
    # release, so a person's choice is lost just before the call that sets it
    [ -z "${OTHER_LATEST:-}" ] \
      || ! grep -q -e --latest=true "$GH_STATE/other-before" || continue
    want=$2
    if [ "$want" = own ]; then
      want="build-1111111"
      [ "$(jq .isPrerelease "$GH_STATE/release")" = true ] || want=$tag
    fi
    got=$(cat "$GH_STATE/latest")
    [ "$got" = "$want" ] \
      || fail "$name $at: the latest is $got, expected $want"
    ! grep -q '^::warning' "$work/out.log" || {
      fail "$name $at: warned"
      cat "$work/out.log"
    }
  done
  [ "$at" -gt 3 ] || fail "$name: ran at $((at - 1)) points"
}
new_tag="build-${next::7}"
# doc has errors and cv does not: a new release, a clean one and one that has
# errors already
errors_first() {
  ROOT_FILE=doc.tex WARNING="compiled with errors" OTHER=cv.tex \
    OTHER_WARNING='' meanwhile "$1, errors first" build-1111111
}
clean_first() {
  ROOT_FILE=cv.tex WARNING='' OTHER=doc.tex \
    OTHER_WARNING="compiled with errors" \
    meanwhile "$1, clean first" build-1111111
}
for order in errors_first clean_first; do
  RELEASE='' LATEST=build-1111111 "$order" new
  "$order" rebuilt
  RELEASE=$(release true doc "$errors" cv "") LATEST=build-1111111 \
    "$order" "still errors"
done
WARNING="compiled with errors" OTHER=cv.tex \
  meanwhile "both with errors" build-1111111
# Two runs on one commit, of which one compiles with errors
WARNING="compiled with errors" OTHER=doc.tex OTHER_WARNING='' \
  meanwhile "one clean" own
WARNING='' OTHER=doc.tex OTHER_WARNING="compiled with errors" \
  meanwhile "one with errors" own
RELEASE=$(release true doc "$errors" cv "") LATEST=build-1111111 WARNING='' \
  OTHER=doc.tex OTHER_WARNING="compiled with errors" \
  meanwhile "errors again" own
RELEASE=$(release true doc "$errors" cv "$errors") LATEST=build-1111111 \
  WARNING='' OTHER=cv.tex meanwhile "both turn clean" "$tag"
# A build of a newer commit
export BRANCH="$next $BRANCH"
WARNING="compiled with errors" OTHER=doc.tex OTHER_SHA=$next \
  OTHER_WARNING='' meanwhile "newer build" "$new_tag"
WARNING="compiled with errors" OTHER=doc.tex OTHER_SHA=$next \
  meanwhile "newer build with errors" build-1111111
# The newer build is the latest, and both are rebuilt with errors
OTHERS="$clean
$(build "$next" false doc "")" LATEST=$new_tag OTHER=doc.tex OTHER_SHA=$next \
  WARNING="compiled with errors" meanwhile "both rebuilt" build-1111111
# This job is late, and the newer build becomes a prerelease meanwhile
RELEASE='' OTHERS="$clean
$(build "$next" false doc "")" LATEST=$new_tag WARNING='' OTHER=doc.tex \
  OTHER_SHA=$next OTHER_WARNING="compiled with errors" \
  meanwhile "late, newer turns bad" "$tag"
export BRANCH=${BRANCH#* }
# prune-releases.sh, or a person, deletes the release that would be chosen
WARNING="compiled with errors" OTHER_DELETES=build-1111111 \
  meanwhile "chosen one deleted" build-7777777
# A person publishes a release
WARNING="compiled with errors" OTHER_LATEST=v2.0 meanwhile person v2.0
unset BRANCH OTHERS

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
