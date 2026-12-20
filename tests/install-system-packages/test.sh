#!/usr/bin/env bash
# Runs scripts/install-system-packages.sh against a stub sudo that records its
# calls and does nothing, with the core fonts, gs and fc-list faked as
# already in place: valid system_packages reach apt-get after the defaults,
# and invalid names fail before anything is installed. Run from anywhere;
# needs only bash.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
script="$repo_root/scripts/install-system-packages.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Everything installed() checks for, so the first attempt counts
export MSCOREFONTS_DIR="$work/fonts"
mkdir "$MSCOREFONTS_DIR"
for font in Andale_Mono Arial Arial_Black Comic_Sans_MS Courier_New Georgia \
  Impact Times_New_Roman Trebuchet_MS Verdana Webdings; do
  touch "$MSCOREFONTS_DIR/$font.ttf"
done
mkdir "$work/bin"
printf '#!/bin/sh\n' > "$work/bin/gs"
printf '#!/bin/sh\necho Inconsolata.otf: Inconsolata\n' > "$work/bin/fc-list"
# The stub logs each call as one line, each argument quoted with printf %q so
# argument boundaries show
cat > "$work/bin/sudo" <<'STUB'
#!/usr/bin/env bash
printf '%q ' "$@" >> "$SUDO_LOG"
echo >> "$SUDO_LOG"
STUB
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

if [ "$failures" -gt 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "All checks passed"
