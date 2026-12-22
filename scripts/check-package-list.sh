#!/usr/bin/env bash
# Decides whether build_latex hands over to update_packages, which
# regenerates PACKAGE_LIST, instead of compiling with it; sets the step
# output update_packages=true if so.
#
# Before the install (no argument): when UPDATE is true, the list does not
# exist, the run overrides the TeX Live release (OVERRIDE, other than
# CONFIGURED), the list was generated for another engine than ENGINE, or
# SHELL_ESCAPE is true and it was generated without.
# After the install ("installed"): when INSTALL_OUTCOME is not success, or
# the list was generated on another release than the one installed. That is
# checked only now, since which release latest installs is known only once
# installed.
#
# What the list was generated for is its "# TeX Live 2019, engine -xelatex"
# line, which list-packages.sh writes, with ", shell escape" at its end if
# that was on. A list without one matches any release and engine.
set -euo pipefail

list=${PACKAGE_LIST:-texlive-packages.txt}

regenerate() {
  [ -z "$*" ] || echo "::notice title=Regenerating the package list::$*"
  echo "update_packages=true" >> "${GITHUB_OUTPUT:-/dev/null}"
  exit 0
}

generated_for() {
  grep -E '^# TeX Live [0-9]{4}, engine [^ ,]+(, shell escape)?$' "$list" \
    | tail -n 1 || true
}

case "${1:-}" in
  "")
    [ "${UPDATE:-false}" != true ] || regenerate
    [ -f "$list" ] || regenerate
    # The committed list is for CONFIGURED; package names differ between
    # releases, so another one needs its own list
    if [ -n "${OVERRIDE:-}" ] && [ "$OVERRIDE" != "${CONFIGURED:-}" ]; then
      regenerate
    fi
    line=$(generated_for)
    listed_engine=${line%, shell escape}
    listed_engine=${listed_engine##* }
    if [ -n "$line" ] && [ "$listed_engine" != "$ENGINE" ]; then
      regenerate "$list was generated for engine $listed_engine, and" \
        "this build uses $ENGINE."
    fi
    # A program that is missing may leave the document without its output but
    # with no error, which nothing after the compile would notice. The other
    # way round, the list only has more than the build needs.
    if [ "${SHELL_ESCAPE:-}" = true ] && [[ $line != *", shell escape" ]]; then
      regenerate "$list was generated without shell_escape."
    fi
    ;;
  installed)
    # A list for another release can name a package this one lacks, or one
    # TeX Live has since renamed; regenerating it is the fix. A mirror that
    # failed lands here too, and then fails the update_packages job's
    # install as well.
    if [ "${INSTALL_OUTCOME:-}" != success ]; then
      echo "::warning title=Package list not installed::Installing $list" \
        "failed, so it is regenerated. See the Install TeX Live step."
      regenerate
    fi
    line=$(generated_for)
    [ -n "$line" ] || exit 0
    listed_year=${line#"# TeX Live "}
    listed_year=${listed_year%%,*}
    installed=$("$(dirname "$0")/texlive-year.sh")
    if [ "$listed_year" != "$installed" ]; then
      regenerate "$list was generated on TeX Live $listed_year, and this" \
        "build installed TeX Live $installed."
    fi
    ;;
  *)
    echo "::error::unknown argument '$1'" >&2
    exit 1
    ;;
esac
