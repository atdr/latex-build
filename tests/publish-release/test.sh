#!/usr/bin/env bash
# Runs scripts/publish-release.sh against a stub gh that records its calls and
# returns scripted results: a new release, a rebuild of an existing one, and
# the create race. Run from anywhere; needs only bash and git.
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
    # The queries of update_flags, on state the scenario sets
    case "$*" in
      *isPrerelease*) echo "${IS_PRERELEASE:-false}"; exit ;;
      *assets*)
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
    echo "$HEAD_SHA"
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
labelled='[{"label": "doc.pdf (compiled with errors)"}]'
other='[{"label": ""}, {"label": "b.pdf (compiled with errors)"}]'
queries="$(line release view "$tag" --json isPrerelease --jq .isPrerelease)
$(line release view "$tag" --json assets --jq \
  'any(.assets[]; .label // "" | endswith(" (compiled with errors)"))')"
head=$(line api repos/owner/repo/git/ref/heads/main --jq .object.sha)

# A new release: a prerelease only for a PDF that compiled with errors
VIEW_FAILS=1 run_case prerelease-clean 0
expect_log prerelease-clean "$view" "$create"
WARNING="compiled with errors" VIEW_FAILS=1 run_case prerelease-errors 0
expect_log prerelease-errors "$view" "$(line release create "$tag" \
  "doc.pdf#$errors" --target "$SHA" --title "$title" --notes "$warned" \
  --prerelease)"
expect_output prerelease-errors "${outputs[@]}"

# A rebuild with errors turns a clean release into a prerelease
WARNING="compiled with errors" ASSETS=$labelled run_case turns-bad 0
expect_log turns-bad "$view" \
  "$(line release upload "$tag" "doc.pdf#$errors" --clobber)" "$queries" \
  "$(line release edit "$tag" --notes "$warned" --prerelease --latest=false)"

# A clean rebuild clears it: "Latest" only where no commit followed this one
IS_PRERELEASE=true ASSETS='[{"label": ""}]' HEAD_SHA=$SHA \
  run_case turns-clean 0
expect_log turns-clean "$view" "$upload" "$queries" "$head" \
  "$(line release edit "$tag" --notes "$notes" --prerelease=false --latest)"
IS_PRERELEASE=true ASSETS='[{"label": ""}]' HEAD_SHA=other \
  run_case turns-clean-old 0
expect_log turns-clean-old "$view" "$upload" "$queries" "$head" \
  "$(line release edit "$tag" --notes "$notes" --prerelease=false \
    --latest=false)"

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
