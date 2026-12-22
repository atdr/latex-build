#!/usr/bin/env bash
# Makes TeX Live's rungs, which xdvipdfmx runs to convert EPS figures, work
# with only the listed packages installed. A list made before the document
# had such a figure, or before list-packages.sh recorded every program, does
# not cover it, so rungs may be absent (TeX Live 2016) or present without the
# script it launches (recent releases). On Unix rungs only runs gs, so write that in its place, next
# to xdvipdfmx in TeX Live's bin directory. Run after TeX Live is installed.
# Only xdvipdfmx needs rungs, so do nothing where it is not installed (a
# pdfLaTeX or LuaLaTeX document): there is no bin directory to find, and
# dirname of nothing is the working directory, the caller's checkout.
set -euo pipefail

command -v xdvipdfmx > /dev/null || exit 0

bin=$(dirname "$(command -v xdvipdfmx)")
rm -f "$bin/rungs"
printf '#!/bin/sh\nexec gs "$@"\n' > "$bin/rungs"
chmod +x "$bin/rungs"
