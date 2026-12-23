#!/usr/bin/env bash
# Attaches the compiled PDF to a release tagged build-<short SHA>, creating
# the release or, for a rebuild of the same commit, replacing its PDF and
# notes. The notes name TEXLIVE, the release installed (e.g. "TeX Live
# 2026"); WARNING, if set, is added to them. Sets the step outputs
# release_tag and release_url.
#
# With PRERELEASE_ON_ERRORS=true, a release holding a PDF that compiled with
# errors (WARNING is set) is a prerelease, which GitHub never makes "Latest".
set -euo pipefail

pdf="$(basename "$ROOT_FILE" .tex).pdf"
short=${SHA::7}
tag="build-$short"
# Link the commit explicitly, so the notes show the short SHA wherever they
# are read, not only where GitHub autolinks a full one
commit="[$short]($GITHUB_SERVER_URL/$GITHUB_REPOSITORY/commit/$SHA)"
notes="Compiled from $GITHUB_REF_NAME at $commit using $TEXLIVE."
if [ -n "${WARNING:-}" ]; then
  notes="$notes"$'\n\n'"⚠️ $WARNING"
fi

# Several documents can share one release, each published by a job of its own
# that knows only its own result. The label GitHub shows for a PDF therefore
# records that it compiled with errors, and the release is a prerelease while
# any PDF has that label.
suffix=" (compiled with errors)"
asset=$pdf
flags=()
if [ "${PRERELEASE_ON_ERRORS:-}" = true ] && [ -n "${WARNING:-}" ]; then
  asset="$pdf#$pdf$suffix"
  flags=(--prerelease)
fi

# Whether SHA is still the newest commit of the branch: true or false. The
# workflow's own package list commits do not count, since pushing one starts
# no build that would publish a newer release. The committer is checked as
# well as the author, since a person who rebases one, which does start a
# build, keeps the author.
is_newest() {
  gh api \
    "repos/$GITHUB_REPOSITORY/compare/$SHA...refs/heads/$GITHUB_REF_NAME" \
    --jq '(.status == "identical" or .status == "ahead")
      and .ahead_by == (.commits | length)
      and all(.commits[].commit; .author.name == "github-actions[bot]"
        and .committer.name == "github-actions[bot]"
        and .message == "chore: update TeX Live package list")'
}

# Makes the release a prerelease if any PDF in it has errors, and an ordinary
# one if none has. Other documents' jobs may do the same at the same time, so
# it looks again after each change: whichever job is last leaves it right.
settle_flags() {
  local state newest
  for _ in 1 2 3; do
    state=$(gh release view "$tag" --json isPrerelease,assets --jq \
      "\"\(.isPrerelease) \(any(.assets[]; .label // \"\"
        | endswith(\"$suffix\")))\"")
    case $state in
      "false true")
        gh release edit "$tag" --prerelease --latest=false
        ;;
      "true false")
        # A failed lookup ends the script while the release is still a
        # prerelease, so running the job again can still make it the latest
        newest=$(is_newest)
        gh release edit "$tag" --prerelease=false "--latest=$newest"
        ;;
      *) return ;;
    esac
  done
}

update() {
  # Before the upload, so the latest release never holds a PDF with errors
  [ "${#flags[@]}" -eq 0 ] \
    || gh release edit "$tag" --prerelease --latest=false
  gh release upload "$tag" "$asset" --clobber
  gh release edit "$tag" --notes "$notes"
}

if gh release view "$tag" > /dev/null 2>&1; then
  # Rebuild of the same commit (e.g. with another TeX Live version)
  update
elif ! gh release create "$tag" "$asset" \
  --target "$SHA" \
  --title "Build $short ($(git log -1 --format=%cs "$SHA"))" \
  --notes "$notes" ${flags[@]+"${flags[@]}"}; then
  # Two runs on one commit (a push and a manual run, which callers queue
  # apart) can both find no release; the second create then fails. Update
  # the release the other run made rather than failing the build.
  gh release view "$tag" > /dev/null 2>&1 || exit 1
  update
fi
[ "${PRERELEASE_ON_ERRORS:-}" != true ] || settle_flags

{
  echo "release_tag=$tag"
  echo "release_url=$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/releases/tag/$tag"
} >> "${GITHUB_OUTPUT:-/dev/null}"
