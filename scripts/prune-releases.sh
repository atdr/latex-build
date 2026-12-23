#!/usr/bin/env bash
# Deletes old build releases and their tags, keeping those that hold one of
# the KEEP_RELEASES newest copies of any PDF. Run after publishing.
#
# It deletes from the caller's repository, so it leaves alone anything it is
# not sure about:
#   - only releases this workflow made count at all: a build-<7 hex> tag,
#     github-actions[bot] as the author, and not a draft;
#   - a prerelease (a build with errors, see publish-release.sh) does not
#     count as a copy, so builds with errors never push out a clean one. It
#     goes once KEEP_RELEASES clean copies of each of its PDFs are newer;
#   - copies are counted for each PDF name, as documents that share a
#     repository are not all built each time, and the last PDF of one that
#     seldom changes must not go because another changes often;
#   - the release just published (SHA) and the latest one always stay.
#
# Releases are ordered by the date of their commit, as GitHub does for
# "Latest". The PDF is already published, so a problem here is a warning,
# never a failure.
set -euo pipefail

# Deleting takes several API calls for each release, and the job's token has
# an hourly limit, so the first run in a repository with hundreds of releases
# leaves the rest to later runs
max=${MAX_DELETIONS:-50}

warn() { echo "::warning title=Old releases not pruned::$1"; }

if [[ ! $KEEP_RELEASES =~ ^[0-9]+$ ]]; then
  warn "keep_releases must be a whole number, not $KEEP_RELEASES."
  exit 0
fi
[ "$KEEP_RELEASES" -gt 0 ] || exit 0

# None is normal (404), as every release can be a prerelease. After any other
# failure it is not known which release must stay.
err=$(mktemp)
trap 'rm -f "$err"' EXIT
if ! latest=$(gh api "repos/$GITHUB_REPOSITORY/releases/latest" \
  --jq .tag_name 2> "$err"); then
  latest=
  if ! grep -q 'HTTP 404' "$err"; then
    cat "$err" >&2
    warn "Could not look up the latest release."
    exit 0
  fi
fi

if ! releases=$(gh api --paginate \
  "repos/$GITHUB_REPOSITORY/releases?per_page=100" --jq '.[]
    | {tag: .tag_name, author: .author.login, draft, prerelease,
      date: .created_at, published: .published_at,
      pdfs: [.assets[].name]}'); then
  warn "Could not list the releases."
  exit 0
fi

# The first select is what makes a release this workflow's own. One without
# a PDF may be being published right now, so it stays.
old=$(jq -rs --argjson keep "$KEEP_RELEASES" --arg latest "$latest" \
  --arg current "build-${SHA::7}" '
  [.[] | select((.tag | test("^build-[0-9a-f]{7}$"))
    and .author == "github-actions[bot]"
    and (.draft | not) and (.pdfs | length > 0))]
  | sort_by(.date, .published) | reverse
  | reduce .[] as $r ({copies: {}, old: []};
      (.copies as $c | all($r.pdfs[]; ($c[.] // 0) >= $keep)) as $spare
      | if $spare then .old += [$r.tag]
        elif $r.prerelease then .
        else reduce $r.pdfs[] as $pdf (.; .copies[$pdf] += 1) end)
  | .old | map(select(. != $latest and . != $current)) | reverse[]
' <<< "$releases")
[ -n "$old" ] || exit 0

deleted=0
while IFS= read -r tag; do
  if [ "$deleted" -ge "$max" ]; then
    echo "::notice title=Old releases::Deleted $max old releases; later" \
      "runs delete the rest."
    break
  fi
  if gh release delete "$tag" --yes --cleanup-tag; then
    echo "Deleted $tag"
    deleted=$((deleted + 1))
  elif gh release view "$tag" > /dev/null 2>&1; then
    warn "Could not delete $tag; see the step's log."
    break
  fi # Otherwise another document's job deleted it first
done <<< "$old"
echo "Deleted $deleted old build releases"
