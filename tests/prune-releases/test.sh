#!/usr/bin/env bash
# Runs scripts/prune-releases.sh against a stub gh that serves scripted
# releases and records what is deleted. Run from anywhere; needs only bash
# and jq.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
script="$repo_root/scripts/prune-releases.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The stub serves RELEASES and LATEST (none if empty). LATEST_ERROR and
# LIST_FAILS make those calls fail. Deleting the release or tag DELETE_FAILS
# ("release build-..." or "tag build-...") fails with DELETE_ERROR.
mkdir "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
for last; do :; done
case "$*" in
  "api repos/owner/repo/releases/latest "*)
    if [ -n "${LATEST_ERROR:-}" ]; then
      echo "gh: $LATEST_ERROR" >&2
      exit 1
    elif [ -z "${LATEST:-}" ]; then
      echo '{"message": "Not Found"}'
      echo "gh: Not Found (HTTP 404)" >&2
      exit 1
    fi
    echo "$LATEST"
    ;;
  "api --paginate repos/owner/repo/releases?per_page=100 "*)
    [ -z "${LIST_FAILS:-}" ] || exit 1
    jq -c "$last" <<< "$RELEASES"
    ;;
  "api --method DELETE repos/owner/repo/releases/"* | \
    "api --method DELETE repos/owner/repo/git/refs/tags/build-"*)
    # The IDs are made from the tags, see release()
    what="release build-${4##*/id-}"
    [[ $4 == */releases/* ]] || what="tag ${4##*/}"
    echo "$what" >> "$TRIED"
    if [ "$what" = "${DELETE_FAILS:-}" ]; then
      echo "gh: $DELETE_ERROR" >&2
      exit 1
    fi
    echo "$what" >> "$DELETED"
    ;;
  *)
    echo "unexpected call: gh $*" >&2
    exit 2
    ;;
esac
STUB
chmod +x "$work/bin/gh"

export PATH="$work/bin:$PATH"
export GITHUB_REPOSITORY=owner/repo
export DELETED="$work/deleted" TRIED="$work/tried"
export SHA=fffffff000000000000000000000000000000000

failures=0
# expect NAME [TAG]...: runs the script, which must succeed and delete
# exactly these releases, each followed by its tag, in order
expect() {
  local name=$1 want tag
  shift
  want=$(for tag; do printf '%s build-%s\n' release "$tag" tag "$tag"; done)
  expect_calls "$name" "$want"
}

# expect_calls NAME DELETIONS: the same, with the deletions spelled out
expect_calls() {
  local name=$1 want=$2
  : > "$DELETED"
  : > "$TRIED"
  if ! "$script" > "$work/out.log" 2>&1; then
    echo "FAIL: $name: the script failed"
    cat "$work/out.log"
    failures=$((failures + 1))
  elif [ "$(cat "$DELETED")" != "$want" ]; then
    echo "FAIL: $name: unexpected deletions"
    diff <(echo "$want") "$DELETED" || true
    failures=$((failures + 1))
  fi
}

# expect_warning NAME: the last run warned
expect_warning() {
  grep -q '^::warning' "$work/out.log" && return
  echo "FAIL: $1: no warning"
  failures=$((failures + 1))
}

# release DAY TAG [PDFS [CHANGES]]: one release, whose commit is from that
# day of January, with these PDFs (comma separated) and jq CHANGES
release() {
  jq -cn --arg date "2026-01-$1T00:00:00Z" --arg tag "$2" \
    --arg pdfs "${3-main.pdf}" '{id: ($tag | sub("^build-"; "id-")),
      tag_name: $tag, draft: false,
      author: {login: "github-actions[bot]"}, prerelease: false,
      created_at: $date, published_at: $date,
      assets: ($pdfs | split(",") | map({name: ., state: "uploaded"}))} | '"${4:-.}"
}
releases() { RELEASES=$(printf '%s\n' "$@" | jq -s .); }
export RELEASES LATEST=build-fffffff KEEP_RELEASES=2

one=$(release 01 build-0000001)
two=$(release 02 build-0000002)
three=$(release 03 build-0000003)
new=$(release 09 build-fffffff)

# The oldest go, whatever order GitHub lists them in
releases "$two" "$new" "$one" "$three"
expect "oldest" 0000001 0000002
KEEP_RELEASES=4 expect "as many as there are"
KEEP_RELEASES=0 expect "keep all"
for bad in -1 1.5 "" "2; x"; do
  KEEP_RELEASES=$bad expect "not a number: '$bad'"
  expect_warning "not a number: '$bad'"
done

# Only this workflow's own releases count or go
bot='.author.login = "github-actions[bot]"'
releases "$new" "$three" "$(release 01 v1.0.0)" "$(release 01 build-1)" \
  "$(release 01 build-00000012)" "$(release 01 build-ABCDEF0)" \
  "$(release 01 my-build-0000001)" "$(release 01 build-0000004 main.pdf \
    '.author.login = "someone"')" \
  "$(release 01 build-0000005 main.pdf "$bot | .draft = true")" \
  "$(release 01 build-0000006 "")"
expect "not this workflow's releases"
releases "$new" "$one" "$(release 08 build-0000004 main.pdf \
  '.author.login = "someone"')"
expect "someone else's do not count"

# Prereleases do not count, and go once enough clean copies are newer
pre='.prerelease = true'
releases "$new" "$(release 08 build-0000008 main.pdf "$pre")" \
  "$(release 07 build-0000007 main.pdf "$pre")" "$three" \
  "$(release 02 build-0000002 main.pdf "$pre")" "$one"
expect "prereleases" 0000001 0000002
releases "$(release 08 build-0000008 main.pdf "$pre")" \
  "$(release 07 build-0000007 main.pdf "$pre")" "$one"
KEEP_RELEASES=1 LATEST="" expect "only one clean, no latest release"

# With one to keep, the newest clean one before this build stays too
releases "$new" "$(release 08 build-0000008 main.pdf "$pre")" "$three" "$two"
KEEP_RELEASES=1 expect "a clean one to go back to" 0000002

# That holds for each PDF
releases "$(release 09 build-fffffff main.pdf,b.pdf)" \
  "$(release 08 build-0000008 b.pdf)" "$three" \
  "$(release 02 build-0000002 main.pdf,b.pdf)"
KEEP_RELEASES=1 expect "a clean one of each PDF" 0000002

# A release that two pages of the list both have is one copy
releases "$new" "$three" "$three" "$two" "$one"
KEEP_RELEASES=3 expect "listed twice" 0000001

# Only uploaded PDFs are copies, and a release with anything else stays
upload='.assets += [{name: "b.pdf", state: "starter"}]'
notes='.assets += [{name: "notes.txt", state: "uploaded"}]'
releases "$new" "$(release 08 build-0000008 main.pdf \
  '.assets[0].state = "starter"')" "$(release 07 build-0000007 notes.txt)" \
  "$three" "$(release 02 build-0000002 main.pdf "$upload")" \
  "$(release 02 build-0000004 main.pdf "$notes")" "$one"
expect "unfinished uploads and other files" 0000001

# Copies are counted for each PDF: b.pdf was last built long ago, and
# build-0000002 holds a newest copy of only one of its two
releases "$new" "$(release 08 build-0000008)" "$three" \
  "$(release 02 build-0000002 main.pdf,b.pdf)" "$(release 01 build-0000001 \
    b.pdf)" "$(release 01 build-0000000 main.pdf)"
expect "several documents" 0000000 0000003

# The release just published and the latest one stay, however old
releases "$(release 05 build-0000005)" "$(release 04 build-0000004)" \
  "$three" "$two" "$(release 01 build-fffffff)"
LATEST=build-0000002 expect "current and latest" 0000003

# Without knowing the latest release or all releases, nothing goes
releases "$new" "$three" "$two" "$one"
LATEST_ERROR="Server Error (HTTP 502)" expect "latest unknown"
expect_warning "latest unknown"
LIST_FAILS=1 expect "list failure"
expect_warning "list failure"

# A release or tag that cannot be deleted ends it, one that is gone does not
export DELETE_ERROR="Forbidden (HTTP 403)"
DELETE_FAILS="release build-0000001" expect "cannot delete a release"
expect_warning "cannot delete a release"
DELETE_FAILS="tag build-0000001" expect_calls "cannot delete a tag" \
  "release build-0000001"
expect_warning "cannot delete a tag"
DELETE_FAILS="release build-0000001" DELETE_ERROR="Not Found (HTTP 404)" \
  expect_calls "release gone" "tag build-0000001
release build-0000002
tag build-0000002"
DELETE_FAILS="tag build-0000001" \
  DELETE_ERROR="Reference does not exist (HTTP 422)" \
  expect_calls "tag gone" "release build-0000001
release build-0000002
tag build-0000002"

# The limit counts attempts, so releases that are gone use it up too
MAX_DELETIONS=1 expect "limit for one run" 0000001
MAX_DELETIONS=1 DELETE_FAILS="release build-0000001" \
  DELETE_ERROR="Not Found (HTTP 404)" expect_calls "limit with one gone" \
  "tag build-0000001"

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "prune-releases.sh: all checks passed"
