#!/usr/bin/env bash
# Prints the release year (e.g. 2026) of the TeX Live installation that the
# tlmgr on PATH belongs to, which for latest is known only once installed.
# tlmgr --version repeats the first line of the installation's
# release-texlive.txt, "TeX Live (https://tug.org/texlive) version 2026", in
# every release from 2016 on (http:// in the older ones).
set -euo pipefail

version=$(tlmgr --version) || {
  echo "::error::tlmgr --version failed" >&2
  exit 1
}
year=$(sed -nE '/^TeX Live .* version [0-9]{4}/{
  s/.* version ([0-9]{4}).*/\1/p
  q
}' <<< "$version")
if [ -z "$year" ]; then
  echo "::error::tlmgr --version names no TeX Live release:" \
    "${version//$'\n'/ }" >&2
  exit 1
fi
echo "$year"
