#!/usr/bin/env bash
# Runs scripts/install-system-packages.sh against a stub sudo that records its
# calls and runs only mkdir and cp, with the core fonts, gs and fc-list faked:
# valid system_packages reach apt-get after the defaults, invalid names fail
# before anything is installed, system_fonts: false leaves the fonts out, core
# fonts that do not arrive fail the install, and the font cache is filled only
# with a whole set and spares the download when it holds one. Run from
# anywhere; needs only bash.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
script="$repo_root/scripts/install-system-packages.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Everything the script checks for, so the first attempt counts
export MSCOREFONTS_DIR="$work/fonts"
fonts="Andale_Mono Arial Arial_Black Arial_Bold Arial_Bold_Italic \
  Arial_Italic Comic_Sans_MS Comic_Sans_MS_Bold Courier_New \
  Courier_New_Bold Courier_New_Bold_Italic Courier_New_Italic Georgia \
  Georgia_Bold Georgia_Bold_Italic Georgia_Italic Impact Times_New_Roman \
  Times_New_Roman_Bold Times_New_Roman_Bold_Italic Times_New_Roman_Italic \
  Trebuchet_MS Trebuchet_MS_Bold Trebuchet_MS_Bold_Italic \
  Trebuchet_MS_Italic Verdana Verdana_Bold Verdana_Bold_Italic \
  Verdana_Italic Webdings"
# fill_fonts DIR: puts the whole set in DIR, as the installer leaves it
fill_fonts() {
  mkdir -p "$1"
  for font in $fonts; do
    echo font > "$1/$font.ttf"
  done
  ln -sf Arial.ttf "$1/arial.ttf"
}
fill_fonts "$MSCOREFONTS_DIR"
mkdir "$work/bin"
printf '#!/bin/sh\n' > "$work/bin/gs"
printf '#!/bin/sh\necho Inconsolata.otf: Inconsolata\n' > "$work/bin/fc-list"
# The stub logs each call as one line, each argument quoted with printf %q so
# argument boundaries show
cat > "$work/bin/sudo" <<'STUB'
#!/usr/bin/env bash
printf '%q ' "$@" >> "$SUDO_LOG"
echo >> "$SUDO_LOG"
case "$1" in mkdir | cp) "$@" ;; esac
STUB
# The script waits between attempts
printf '#!/bin/sh\n' > "$work/bin/sleep"
chmod +x "$work/bin"/*

export PATH="$work/bin:$PATH"
export SUDO_LOG="$work/sudo.log"

failures=0
fail() {
  echo "FAIL: $*"
  failures=$((failures + 1))
}

# run_case NAME EXPECTED_STATUS SYSTEM_PACKAGES
run_case() {
  : > "$SUDO_LOG"
  status=0
  SYSTEM_PACKAGES=$3 "$script" > "$work/out.log" 2>&1 || status=$?
  if [ "$status" != "$2" ]; then
    fail "$1: exit status $status, expected $2"
    cat "$work/out.log"
  fi
}

defaults='env DEBIAN_FRONTEND=noninteractive apt-get install -y -q'
defaults+=' --no-install-recommends fontconfig ghostscript'
defaults+=' ttf-mscorefonts-installer fonts-inconsolata '
extra='env DEBIAN_FRONTEND=noninteractive apt-get install -y -q'
extra+=' --no-install-recommends --no-remove'

# The last apt-get install call must be LINE
expect_last_install() {
  local last
  last=$(grep 'apt-get install' "$SUDO_LOG" | tail -n 1)
  if [ "$last" != "$2" ]; then
    fail "$1: last install was: $last"
  fi
}

run_case "no system_packages" 0 ""
expect_last_install "no system_packages" "$defaults"

run_case "system_packages" 0 $'python3-pygments  libc++1\n g++-12 '
expect_last_install "system_packages" \
  "$extra python3-pygments libc++1 g++-12 "

for bad in "-o APT::Get::Allow-Unauthenticated=true" "--reinstall" "Foo" \
  "a" "pkg;rm" "\$(id)" "pkg/stable" "*" "ghostscript-"; do
  run_case "invalid: $bad" 1 "python3-pygments $bad"
  if [ -s "$SUDO_LOG" ]; then
    fail "invalid: $bad: sudo ran before the check"
  fi
  if ! grep -q '^::error::system_packages: ' "$work/out.log"; then
    fail "invalid: $bad: no error naming the entry"
    cat "$work/out.log"
  fi
done

no_fonts='env DEBIAN_FRONTEND=noninteractive apt-get install -y -q'
no_fonts+=' --no-install-recommends fontconfig ghostscript '
cached='env DEBIAN_FRONTEND=noninteractive apt-get install -y -q'
cached+=' --no-install-recommends fontconfig ghostscript fonts-inconsolata '
export GITHUB_OUTPUT="$work/output"

# expect_cached NAME yes|no: whether the run said that it filled the cache
expect_cached() {
  local said=no
  if grep -qx 'core_fonts_cached=true' "$GITHUB_OUTPUT"; then
    said=yes
  fi
  if [ "$said" != "$2" ]; then
    fail "$1: core_fonts_cached: $said, expected $2"
  fi
}

# A whole set of installed fonts fills an empty cache, links included
export CORE_FONTS_CACHE="$work/cache"
: > "$GITHUB_OUTPUT"
run_case "fill the cache" 0 ""
expect_last_install "fill the cache" "$defaults"
expect_cached "fill the cache" yes
if ! diff -r "$MSCOREFONTS_DIR" "$CORE_FONTS_CACHE" ||
  [ ! -L "$CORE_FONTS_CACHE/arial.ttf" ]; then
  fail "fill the cache: the cache differs from the installed fonts"
fi

# That cache then replaces the installer and its download
rm -r "$MSCOREFONTS_DIR"
: > "$GITHUB_OUTPUT"
run_case "use the cache" 0 ""
expect_last_install "use the cache" "$cached"
expect_cached "use the cache" no
if ! diff -r "$MSCOREFONTS_DIR" "$CORE_FONTS_CACHE"; then
  fail "use the cache: the installed fonts differ from the cache"
fi

# An incomplete cache is not used, but downloaded again and replaced
rm "$CORE_FONTS_CACHE/Georgia_Italic.ttf"
: > "$GITHUB_OUTPUT"
run_case "incomplete cache" 0 ""
expect_last_install "incomplete cache" "$defaults"
expect_cached "incomplete cache" yes
if [ ! -s "$CORE_FONTS_CACHE/Georgia_Italic.ttf" ]; then
  fail "incomplete cache: the cache still lacks a font"
fi

# A cache that cannot be written costs only the caching: system_packages are
# still installed
: > "$GITHUB_OUTPUT"
CORE_FONTS_CACHE="$work/no/such/cache" \
  run_case "unwritable cache" 0 "fonts-breip"
expect_last_install "unwritable cache" "$extra fonts-breip "
expect_cached "unwritable cache" no

# apt-get succeeds, as it does when SourceForge fails, but one face is not
# there: an error naming it after three attempts, and nothing to cache
rm -r "$CORE_FONTS_CACHE" "$MSCOREFONTS_DIR/Verdana_Bold.ttf"
: > "$GITHUB_OUTPUT"
run_case "missing core font" 1 ""
expect_cached "missing core font" no
if [ -e "$CORE_FONTS_CACHE" ]; then
  fail "missing core font: an incomplete set was put in the cache"
fi
if [ "$(grep -c 'apt-get install' "$SUDO_LOG")" != 3 ]; then
  fail "missing core font: not three attempts"
fi
if ! grep -q "^::error::.*Microsoft's core fonts (Verdana_Bold)" \
  "$work/out.log"; then
  fail "missing core font: no error naming the font"
  cat "$work/out.log"
fi

# Without the system fonts, neither the fonts nor the cache matter, and
# Ghostscript is still installed
rm -r "$MSCOREFONTS_DIR"
printf '#!/bin/sh\n' > "$work/bin/fc-list"
: > "$GITHUB_OUTPUT"
SYSTEM_FONTS=false run_case "system_fonts: false" 0 ""
expect_last_install "system_fonts: false" "$no_fonts"
expect_cached "system_fonts: false" no
if [ -e "$MSCOREFONTS_DIR" ] || [ -e "$CORE_FONTS_CACHE" ]; then
  fail "system_fonts: false: fonts were installed or cached"
fi
SYSTEM_FONTS=false run_case "system_fonts: false, a package" 0 "fonts-breip"
expect_last_install "system_fonts: false, a package" "$extra fonts-breip "

if [ "$failures" -gt 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "All checks passed"
