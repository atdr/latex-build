#!/usr/bin/env bash
# Runs scripts/open-pull-request.sh against a stub gh that serves scripted
# pull requests. Run from anywhere; needs only bash and jq.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The stub serves PULLS, or THEN once a pull request was asked for. LIST_FAILS
# and CREATE_FAILS make those calls fail.
mkdir "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
for last; do :; done
case "$*" in
  "api repos/owner/repo/git/ref/heads/${LIST_REF:-chore/list} --jq "*)
    jq -r "$last" <<< '{"object": {"sha": "new"}}'
    ;;
  "api --method GET repos/owner/repo/pulls -f state=all -f per_page=100 -f base=$GITHUB_REF_NAME -f head=owner:$LIST_BRANCH --jq "*)
    if [ -n "${LIST_FAILS:-}" ]; then
      echo "gh: Resource not accessible by integration (HTTP 403)" >&2
      exit 1
    fi
    [ ! -s "$CREATED" ] || PULLS=${THEN:-$PULLS}
    jq -r "$last" <<< "$PULLS"
    ;;
  "api repos/owner/repo/pulls -f base=$GITHUB_REF_NAME -f head=$LIST_BRANCH "*)
    echo "$*" >> "$CREATED"
    if [ -n "${CREATE_FAILS:-}" ]; then
      echo '{"message": "refused"}'
      echo "gh: $CREATE_FAILS" >&2
      exit 1
    fi
    jq -r "$last" <<< '{"html_url": "https://pr/new"}'
    ;;
  *)
    echo "unexpected call: gh $*" >&2
    exit 2
    ;;
esac
STUB
chmod +x "$work/bin/gh"

export PATH="$work/bin:$PATH" CREATED="$work/created"
export GITHUB_REPOSITORY=owner/repo GITHUB_REF_NAME=main GITHUB_RUN_ID=7
export GITHUB_SERVER_URL=https://github.com
export GITHUB_STEP_SUMMARY="$work/summary"
export LIST_BRANCH=chore/list

failures=0
# expect NAME CREATED LEVEL TEXT: the script passes, asks for CREATED new pull
# requests, and prints one LEVEL (notice or warning) with TEXT, which is in
# the summary too. GitHub decodes %25 in an annotation, so there each % of
# TEXT must be escaped.
expect() {
  local name=$1 created=$2 level=$3 text=$4
  : > "$CREATED"
  : > "$GITHUB_STEP_SUMMARY"
  if ! "$repo_root/scripts/open-pull-request.sh" > "$work/out" 2>&1 \
    || [ "$(grep -c '^api' "$CREATED")" != "$created" ] \
    || [ "$(grep -c '^::' "$work/out")" != 1 ] \
    || ! grep -qF "${text//%/%25}" <(grep "^::$level" "$work/out") \
    || ! grep -qF "$text" "$GITHUB_STEP_SUMMARY"; then
    echo "FAIL: $name"
    cat "$work/out" "$CREATED"
    failures=$((failures + 1))
  fi
}

# pull STATE SHA NUMBER [MERGED_AT]
pull() {
  jq -cn --arg state "$1" --arg sha "$2" --arg url "https://pr/$3" \
    --arg merged "${4:-}" '{state: $state, html_url: $url, head: {sha: $sha},
      merged_at: (if $merged == "" then null else $merged end)}'
}
pulls() { PULLS=$(printf '%s\n' "$@" | jq -s 'map(select(.))'); }
export PULLS

pulls null
expect "none yet" 1 notice https://pr/new
expect "none yet, link" 1 notice "Opened a pull request for \`chore/list\`."
LIST_FAILS=1 expect "may not read" 0 warning "Resource not accessible"
setting="GitHub Actions is not permitted to create or approve pull requests"
CREATE_FAILS="$setting (HTTP 403)" expect "setting off" 1 warning "$setting"
# In a URL these characters need encoding, in a parameter they must not be
GITHUB_REF_NAME="topic#1" LIST_BRANCH="chore/50%23" LIST_REF="chore/50%2523" \
  CREATE_FAILS="$setting (HTTP 403)" expect "encoded in URLs" 1 warning \
  "https://github.com/owner/repo/compare/topic%231...chore/50%2523?expand=1"
link=https://github.com/owner/repo/compare/fix/50%2523%231
link+="...chore/list-fix/50%2523%231?expand=1"
GITHUB_REF_NAME="fix/50%23#1" LIST_BRANCH="chore/list-fix/50%23#1" \
  LIST_REF="chore/list-fix/50%2523%231" CREATE_FAILS="$setting (HTTP 403)" \
  expect "encoded in URLs, both branches" 1 warning \
  "Open it by hand: $link"
LIST_BRANCH="chore/50%23" LIST_REF="chore/50%2523" \
  expect "name as it is in messages" 1 notice \
  "Opened a pull request for \`chore/50%23\`."
THEN=$(pull open new 5 | jq -s .) \
  CREATE_FAILS="A pull request already exists (HTTP 422)" \
  expect "another run was first" 1 notice https://pr/5

pulls "$(pull closed new 6)" "$(pull open new 5)"
expect "open" 0 notice https://pr/5
pulls "$(pull closed new 6)"
expect "closed unmerged" 0 notice https://pr/6
pulls "$(pull closed old 6)" "$(pull closed new 4 2026-01-01)"
expect "closed with another list, or merged" 1 notice https://pr/new

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "open-pull-request.sh: all checks passed"
