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

# Sets flags for a release that exists, once this PDF is uploaded
update_flags() {
  local prerelease errors head
  prerelease=$(gh release view "$tag" --json isPrerelease --jq .isPrerelease)
  errors=$(gh release view "$tag" --json assets --jq \
    "any(.assets[]; .label // \"\" | endswith(\"$suffix\"))")
  flags=()
  if [ "$errors" = true ]; then
    flags=(--prerelease --latest=false)
  elif [ "$prerelease" = true ]; then
    # Clean again. It is the latest release only if no commit followed it.
    head=$(gh api "repos/$GITHUB_REPOSITORY/git/ref/heads/$GITHUB_REF_NAME" \
      --jq .object.sha) || head=
    flags=(--prerelease=false --latest=false)
    [ "$head" != "$SHA" ] || flags=(--prerelease=false --latest)
  fi
}

update() {
  gh release upload "$tag" "$asset" --clobber
  [ "${PRERELEASE_ON_ERRORS:-}" != true ] || update_flags
  gh release edit "$tag" --notes "$notes" ${flags[@]+"${flags[@]}"}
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

{
  echo "release_tag=$tag"
  echo "release_url=$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/releases/tag/$tag"
} >> "${GITHUB_OUTPUT:-/dev/null}"
