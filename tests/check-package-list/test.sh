#!/usr/bin/env bash
# Runs scripts/check-package-list.sh and scripts/texlive-year.sh against
# package lists with and without a "# TeX Live <year>, engine <flag>" line,
# and a stub tlmgr that prints a given release's --version output. Run from
# anywhere; needs only bash.
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
check="$repo_root/scripts/check-package-list.sh"
year_script="$repo_root/scripts/texlive-year.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The stub prints tlmgr --version as TLMGR_YEAR's release does (http:// up
# to 2016's, https:// later), or nothing naming a release when TLMGR_YEAR is
# empty, and records that it ran
mkdir "$work/bin"
cat > "$work/bin/tlmgr" <<'STUB'
#!/usr/bin/env bash
touch "$TLMGR_RAN"
echo "tlmgr revision 12345 (2016-08-19 23:13:20 +0200)"
echo "tlmgr using installation: /usr/local/texlive/${TLMGR_YEAR:-x}"
[ -n "${TLMGR_YEAR:-}" ] || exit 0
scheme=https
((TLMGR_YEAR > 2016)) || scheme=http
echo "TeX Live ($scheme://tug.org/texlive) version $TLMGR_YEAR"
STUB
chmod +x "$work/bin/tlmgr"

export PATH="$work/bin:$PATH"
export PACKAGE_LIST="$work/texlive-packages.txt"
export GITHUB_OUTPUT="$work/output"
export TLMGR_RAN="$work/tlmgr-ran"
export ENGINE=-pdf
export TLMGR_YEAR=2016

failures=0
fail() {
  echo "FAIL: $*"
  failures=$((failures + 1))
}

# list HEADER_LINE...: writes the package list with these comment lines
list() {
  {
    echo "# TeX Live packages to install (tlmgr package names)."
    printf '%s\n' "$@"
    echo latex
  } > "$PACKAGE_LIST"
}

# expect NAME FLAGGED [ARG]: runs the check (with ARG), which must succeed
# and set update_packages=true exactly when FLAGGED is true
expect() {
  local name=$1 want=$2
  shift 2
  : > "$GITHUB_OUTPUT"
  rm -f "$TLMGR_RAN"
  if ! "$check" "$@" > "$work/out.log" 2>&1; then
    fail "$name: the check failed"
    cat "$work/out.log"
    return
  fi
  local got=false
  if grep -qx 'update_packages=true' "$GITHUB_OUTPUT"; then
    got=true
  fi
  if [ "$got" != "$want" ]; then
    fail "$name: update_packages $got, expected $want"
    cat "$work/out.log"
  fi
}

# Before the install
list
expect "headerless list" false
UPDATE=true expect "update_packages set" true
OVERRIDE=latest CONFIGURED=2016 expect "another release" true
OVERRIDE=2016 CONFIGURED=2016 expect "override of the same release" false
list "# TeX Live 2016, engine -pdf"
expect "same engine" false
list "# TeX Live 2016, engine -xelatex"
expect "other engine" true
if ! grep -q 'generated for engine -xelatex' "$work/out.log"; then
  fail "other engine: no notice naming the engine"
fi
# The last line counts, as list-packages.sh rewrites any earlier one
list "# TeX Live 2016, engine -xelatex" "# TeX Live 2016, engine -pdf"
expect "last header line" false
# shell_escape: a list made without it may lack the programs it runs
SHELL_ESCAPE=true expect "shell escape turned on" true
if ! grep -q 'generated without shell_escape' "$work/out.log"; then
  fail "shell escape turned on: no notice saying so"
fi
SHELL_ESCAPE=false expect "shell escape off" false
list
SHELL_ESCAPE=true expect "shell escape, headerless list" true
list "# TeX Live 2016, engine -pdf, shell escape"
SHELL_ESCAPE=true expect "shell escape, same engine" false
SHELL_ESCAPE=false expect "shell escape turned off" false
ENGINE=-xelatex SHELL_ESCAPE=true expect "shell escape, other engine" true
if ! grep -q 'generated for engine -pdf,' "$work/out.log"; then
  fail "shell escape, other engine: no notice naming the engine"
fi
rm "$PACKAGE_LIST"
expect "no list" true

# After the install
export INSTALL_OUTCOME=success
list
expect "installed, headerless list" false installed
if [ -e "$TLMGR_RAN" ]; then
  fail "installed, headerless list: read the release it does not need"
fi
INSTALL_OUTCOME=failure expect "install failed" true installed
list "# TeX Live 2016, engine -pdf"
expect "installed the listed release" false installed
TLMGR_YEAR=2026 expect "installed a later release" true installed
if ! grep -q 'generated on TeX Live 2016.*installed TeX Live 2026' \
  "$work/out.log"; then
  fail "installed a later release: no notice naming both releases"
fi
list "# TeX Live 2016, engine -pdf, shell escape"
expect "installed the listed release, shell escape" false installed
# The engine is checked before the install only
list "# TeX Live 2016, engine -xelatex"
expect "installed, other engine" false installed

# texlive-year.sh on its own
for year in 2016 2026; do
  got=$(TLMGR_YEAR=$year "$year_script" 2> "$work/out.log") || true
  [ "$got" = "$year" ] || fail "texlive-year.sh read '$got' for $year"
done
if TLMGR_YEAR="" "$year_script" > /dev/null 2>&1; then
  fail "texlive-year.sh succeeded with no release in tlmgr --version"
fi

if ((failures)); then
  echo "$failures check(s) failed"
  exit 1
fi
echo "All checks passed"
