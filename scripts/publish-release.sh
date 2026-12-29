#!/usr/bin/env bash
# Attaches the compiled PDF to a release tagged build-<short SHA>, creating
# the release or, for a rebuild of the same commit, replacing its PDF and
# notes. The notes name TEXLIVE, the release installed (e.g. "TeX Live
# 2026"); WARNING, if set, is added to them. The title starts with the names
# of the PDFs in the release. Sets the step outputs release_tag and
# release_url.
#
# With PRERELEASE_ON_ERRORS=true, a release holding a PDF that compiled with
# errors (WARNING is set) is a prerelease, which GitHub never makes "Latest".
# Where that release was "Latest", the newest clean build takes its place.
set -euo pipefail

document=$(basename "$ROOT_FILE" .tex)
pdf="$document.pdf"
short=${SHA::7}
tag="build-$short"
build="Build $short ($(git log -1 --format=%cs "$SHA"))"
title="$document: $build"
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

# Prints the tag of the latest release if this workflow made it, "-" if
# someone else did, and nothing if there is none (404).
latest_build() {
  local err found
  err=$(mktemp)
  if ! found=$(gh api "repos/$GITHUB_REPOSITORY/releases/latest" --jq '
    if (.tag_name | test("^build-[0-9a-f]{7}$"))
      and .author.login == "github-actions[bot]"
    then .tag_name else "-" end' 2> "$err"); then
    # gh prints the body of a failed answer too
    found=
    if ! grep -q 'HTTP 404' "$err"; then
      cat "$err" >&2
      rm -f "$err"
      return 1
    fi
  fi
  rm -f "$err"
  echo "$found"
}

warn_latest() {
  echo "::warning title=Latest release not checked::The repository's latest" \
    "release may not be the newest build without errors; see the step's log."
}

# Whether the latest release is one of the workflow's that a build of SHA must
# not replace: its commit follows SHA, or SHA is no longer on the branch, as
# after a force push. After a failed lookup the answer is no, which leaves the
# choice to GitHub.
is_superseded() {
  local latest status
  if ! latest=$(latest_build); then
    warn_latest
    return 1
  fi
  [[ $latest == build-* ]] || return
  if ! status=$(gh api \
    "repos/$GITHUB_REPOSITORY/compare/$SHA...refs/tags/$latest" \
    --jq .status); then
    warn_latest
    return 1
  fi
  [ "$status" != ahead ] || return 0
  if ! status=$(gh api \
    "repos/$GITHUB_REPOSITORY/compare/$SHA...refs/heads/$GITHUB_REF_NAME" \
    --jq .status); then
    warn_latest
    return 1
  fi
  [ "$status" != ahead ] && [ "$status" != identical ]
}

# newest_clean [TAG]: prints the tag of the workflow's release, other than
# TAG, that is the newest clean build, or nothing if there is none.
#
# Newest goes by the order of the branch's commits, read from the API since
# the checkout holds only one. A release's own dates do not give it: a rebuild
# publishes an old commit late, and commits can share a date. The notes are
# read too, as a build with errors is an ordinary release, with no label, if
# it was published before the caller set prerelease_on_errors. Not those of
# this job's own release, whose flag is settled: they can be another run's.
newest_clean() {
  local tags commits found page
  tags=$(gh api --paginate \
    "repos/$GITHUB_REPOSITORY/releases?per_page=100" --jq ".[]
      | select((.tag_name | test(\"^build-[0-9a-f]{7}\$\"))
        and .tag_name != \"${1:-}\"
        and .author.login == \"github-actions[bot]\"
        and (.draft or .prerelease | not)
        and any(.assets[]; .state == \"uploaded\"
          and (.name | endswith(\".pdf\")))
        and all(.assets[]; .label // \"\" | endswith(\"$suffix\") | not)
        and (.tag_name == \"$tag\"
          or (.body // \"\" | contains(\"⚠️\") | not)))
      | .tag_name") || return
  [ -n "$tags" ] || return 0
  # The limit is for a branch that was rewritten and has none of them. Beyond
  # it the answer is not known, so that counts as a failed lookup.
  for page in {1..10}; do
    commits=$(gh api -X GET "repos/$GITHUB_REPOSITORY/commits" \
      -f "sha=refs/heads/$GITHUB_REF_NAME" -F per_page=100 \
      -F "page=$page" --jq '.[] | "build-\(.sha[:7])"') || return
    found=$(awk 'NR == FNR { clean[$0]; next } $0 in clean { print; exit }' \
      <(echo "$tags") <(echo "$commits"))
    if [ -n "$found" ]; then
      echo "$found"
      return
    fi
    [ "$(wc -l <<< "$commits")" -eq 100 ] || return 0
  done
  return 1
}

# Whether this job took "Latest" from a release or gave it to one, and whether
# it did so without being able to choose the next one
moved_latest=
left_to_github=

# Makes the release a prerelease. If it is the latest one, GitHub would choose
# another, not always the newest, so the newest clean one is made the latest
# first. A latest release that is not this one is left alone. If it becomes the
# latest during the lookups, that holds only for one the workflow did not make:
# a person's choice of a build looks the same as another job's, which may be
# out of date, so settle_latest replaces it with the newest clean one.
demote() {
  local latest wanted
  if ! latest=$(latest_build); then
    warn_latest
  elif [ "$latest" = "$tag" ]; then
    moved_latest=true
    # settle_latest tries again if this fails
    if ! wanted=$(newest_clean "$tag") || ! latest=$(latest_build); then
      left_to_github=true
    elif [ -n "$wanted" ] && [ "$latest" = "$tag" ]; then
      gh release edit "$wanted" --latest=true || left_to_github=true
    fi
  fi
  gh release edit "$tag" --prerelease --latest=false
  # Another job may have made this release the latest since the first lookup
  if [ -z "$moved_latest" ]; then
    [ "$(latest_build)" = "$latest" ] || moved_latest=true
  fi
}

# Makes the newest clean build the latest release, if this job moved "Latest"
# at all. Another job may since have published a newer one, changed this
# release's flag or pruned the one chosen, so it looks again after each
# change: whichever job is last leaves it right. A release that someone else
# made the latest meanwhile stays, but it may be GitHub's choice if this job
# could not make one. Fails if "Latest" may be wrong, also where it is a build
# with errors from before the caller set prerelease_on_errors and no clean one
# can replace it.
settle_latest() {
  local latest wanted
  [ -n "$moved_latest" ] || return 0
  for _ in {1..5}; do
    wanted=$(newest_clean) || return
    latest=$(latest_build) || return
    if [ "$latest" = - ]; then
      [ -z "$left_to_github" ]
      return
    fi
    [ "$latest" != "$wanted" ] || return 0
    [ -z "$wanted" ] || gh release edit "$wanted" --latest=true || true
  done
  return 1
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
        demote
        ;;
      "true false")
        # A failed lookup ends the script while the release is still a
        # prerelease, so running the job again can still make it the latest
        newest=$(is_newest)
        gh release edit "$tag" --prerelease=false "--latest=$newest"
        [ "$newest" != true ] || moved_latest=true
        ;;
      *) return ;;
    esac
  done
}

# Prints the title the release should have, or nothing if it has it already
# or someone chose their own. Reads the release's name and assets as JSON.
#
# The workflow's own titles are the one without names, from before titles had
# them; the one this job creates a release with, as GitHub may have changed
# characters in the attached name (a space becomes a dot); and those that
# list attached PDFs as below. Anything else was edited by hand, even if it
# only has words put in front.
new_title() {
  jq -r --arg build "$build" --arg created "$title" '
    def sorted: sort_by(ascii_downcase, .);
    # One still uploading is left to the job that uploads it
    ([.assets[] | select(.state == "uploaded") | .name
      | select(endswith(".pdf")) | rtrimstr(".pdf")] | sorted) as $names
    | (if ($names | length) < 5 then $names | join(", ")
      else "\($names[:3] | join(", ")) and \(($names | length) - 3) more"
      end + ": " + $build) as $title
    | def own:
        . == $build or . == $created or (endswith(": " + $build)
          and (rtrimstr(": " + $build) as $list
            | ($list | sub(" and [0-9]+ more$"; "")) as $shown
            | ($shown | split(", ")) as $shown_names
            | $shown_names == ($shown_names | sorted)
              and $shown_names - $names == []
              and if $shown == $list then ($shown_names | length) < 5
                else ($shown_names | length) == 3 end));
    .name | select($names != [] and . != $title and own) | $title'
}

# Names every PDF in the release in its title. Other documents' jobs may add
# theirs at the same time, so it looks again after each change: whichever job
# is last leaves it right. The limit only stops an endless loop.
settle_title() {
  local release wanted
  for _ in {1..10}; do
    release=$(gh release view "$tag" --json name,assets) || return
    wanted=$(new_title <<< "$release") || return
    [ -n "$wanted" ] || return 0
    gh release edit "$tag" --title "$wanted" || return
  done
}

update() {
  # Before the upload, so the latest release never holds a PDF with errors
  [ "${#flags[@]}" -eq 0 ] || demote
  gh release upload "$tag" "$asset" --clobber
  gh release edit "$tag" --notes "$notes"
}

# Whether the release is published. `gh release view` finds drafts as well, and
# `gh release create` keeps the release a draft while it uploads the PDF. A job
# that changed another one's draft would decide about "Latest" before that
# release can be the latest, and GitHub's choice on publishing it would stay.
is_published() {
  gh api "repos/$GITHUB_REPOSITORY/releases/tags/$tag" > /dev/null 2>&1
}

late=
if is_published; then
  # Rebuild of the same commit (e.g. with another TeX Live version)
  update
else
  # A new release becomes the latest unless told otherwise, even one for an
  # older commit, as in a slow build or a rerun
  create_flags=(${flags[@]+"${flags[@]}"})
  if [ "${#flags[@]}" -eq 0 ] && is_superseded; then
    create_flags=(--latest=false)
    late=true
  fi
  if ! gh release create "$tag" "$asset" \
    --target "$SHA" \
    --title "$title" \
    --notes "$notes" ${create_flags[@]+"${create_flags[@]}"}; then
    # Two runs on one commit (a push and a manual run, which callers queue
    # apart) or two documents' jobs can both find no release; the second
    # create then fails, and gh deletes its draft. Update the release the
    # other one made rather than failing the build.
    is_published || exit 1
    update
  fi
fi
# The PDF is published by now, so a wrong title is not worth failing for
settle_title || echo "::warning title=Release title not updated::The PDF" \
  "is published, but the title of $tag may not name every document in it;" \
  "see the step's log."
if [ "${PRERELEASE_ON_ERRORS:-}" = true ]; then
  settle_flags
  # The newer build may have become a prerelease since this job looked, before
  # this release was there to take its place
  [ -z "$late" ] || is_superseded || moved_latest=true
  settle_latest || warn_latest
fi

{
  echo "release_tag=$tag"
  echo "release_url=$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/releases/tag/$tag"
} >> "${GITHUB_OUTPUT:-/dev/null}"
