#!/usr/bin/env bash
# Picks where to install TeX Live VERSION (a release year, or latest) from,
# for zauguin/install-texlive, and with SELECT_IMAGE=true which
# texlive/texlive image to generate the package list in. Sets the step
# outputs version, repository, image and same_release (true when the image
# and the install are the same release, so the list may be committed), and
# TEXLIVE (e.g. "TeX Live 2017") for the release notes.
#
# Whether VERSION is a past release is decided from the year, never from a
# failed download: a past release's frozen archive and image must be
# reachable, or the step fails.
set -euo pipefail

out="${GITHUB_OUTPUT:-/dev/null}"
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"
# Frozen archives, tried in order. Plain HTTP, as older installers (2016)
# cannot download over HTTPS; tlmgr still verifies the signature.
mirrors="${HISTORIC_MIRRORS:-http://ftp.math.utah.edu/pub/tex/historic
http://ftp.tu-chemnitz.de/pub/tug/historic}"
hub=https://hub.docker.com/v2/namespaces/texlive/repositories
tags="${IMAGE_TAGS_API:-$hub/texlive/tags}"
attempts="${PROBE_ATTEMPTS:-4}"
delay="${PROBE_DELAY:-5}"

# Prints found or absent for URL, retrying anything else (a timeout, a rate
# limit, a server error) with backoff; prints unreachable if it never answers
probe() {
  local code wait="$delay" i
  for ((i = 1; i <= attempts; i++)); do
    # curl can print a status and still fail (headers cut off, a timeout),
    # so only a probe that completed counts as found or absent
    if ! code=$(curl -s -o /dev/null -IL --max-time 30 -w '%{http_code}' \
      "$1"); then
      code="${code:-000} (curl failed)"
    fi
    case "$code" in
      200) echo found; return ;;
      404) echo absent; return ;;
    esac
    echo "Probe $i/$attempts of $1 returned ${code:-nothing}" >&2
    if ((i < attempts)); then
      sleep "$wait"
      wait=$((wait * 2))
    fi
  done
  echo unreachable
}

finish() {
  local from="${repository:-a mirror chosen by install-texlive}"
  echo "TeX Live $VERSION: installing from $from"
  [ -z "$image" ] || echo "Listing packages in texlive/texlive:$image"
  {
    echo "image=$image"
    echo "repository=$repository"
    echo "same_release=$same_release"
  } >> "$out"
  {
    echo "### TeX Live $VERSION"
    echo
    if [ "$SELECT_IMAGE" = true ]; then
      echo "- Package list image: \`texlive/texlive:$image\`"
    fi
    echo "- Install repository: $from"
    if [ "$same_release" != true ]; then
      echo "- The image is a later release than the install, so the" \
        "package list is not committed."
    fi
  } >> "$summary"
  exit 0
}

SELECT_IMAGE="${SELECT_IMAGE:-false}"
image="" repository="" same_release=true state=""
[ "$SELECT_IMAGE" = true ] && image=latest

if [ "$VERSION" = latest ]; then
  echo "TEXLIVE=TeX Live (latest)" >> "${GITHUB_ENV:-/dev/null}"
  finish
fi
if ! [[ "$VERSION" =~ ^[0-9]{4}$ ]]; then
  echo "::error::texlive_version must be a release year or latest," \
    "not '$VERSION'"
  exit 1
fi
echo "version=$VERSION" >> "$out"
echo "TEXLIVE=TeX Live $VERSION" >> "${GITHUB_ENV:-/dev/null}"

year="${CURRENT_YEAR:-$(date -u +%Y)}"
if ((VERSION > year)); then
  echo "::error::TeX Live $VERSION is not released yet"
  exit 1
fi
# The current year's release is not frozen yet, so install-texlive picks a
# mirror for it and the list is generated in latest.
((VERSION == year)) && finish
# Last year's release stays current until the next one comes out (usually
# in spring), and only then gets its frozen archive and image; until then
# it is absent, which here means current. Older releases must have both.
recent=false
((VERSION == year - 1)) && recent=true

# An archive found on any mirror wins. Without one, last year counts as
# current only if every mirror answered 404: one that could not be reached
# might have had it.
seen=""
for mirror in $mirrors; do
  candidate="$mirror/systems/texlive/$VERSION/tlnet-final"
  state=$(probe "$candidate/install-tl-unx.tar.gz")
  seen="$seen $mirror: $state;"
  [ "$state" = found ] && repository="$candidate" && break
done
if [ -z "$repository" ] && { [ "$recent" = false ] \
  || [[ "$seen" == *unreachable* ]]; }; then
  echo "::error::No historic mirror has TeX Live $VERSION's frozen" \
    "archive:${seen%;}"
  exit 1
fi

if [ "$SELECT_IMAGE" = true ]; then
  state=$(probe "$tags/TL$VERSION-historic")
  if [ "$state" = found ]; then
    image="TL$VERSION-historic"
  elif [ "$recent" = false ] || [ "$state" = unreachable ]; then
    echo "::error::Image texlive/texlive:TL$VERSION-historic is $state"
    exit 1
  elif [ -n "$repository" ]; then
    # Frozen archive out, image not yet: latest is the next release
    echo "::warning::No texlive/texlive:TL$VERSION-historic image yet;" \
      "listing packages in latest, a later release, so the list is" \
      "not committed"
    same_release=false
  fi
fi
finish
