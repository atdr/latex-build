#!/usr/bin/env bash
# Explains, as an error on the run, that latexmk did not write ROOT_FILE's PDF
# where the workflow looks for it. compile.sh and list-packages.sh run it when
# the build gives no other reason. Also in the job summary, except from
# list-packages.sh: its container does not have that file.
set -euo pipefail

pdf="$(basename "$ROOT_FILE" .tex).pdf"
found="latexmk wrote no $pdf at the root of the repository, where the"
found+=" workflow expects the PDF of $ROOT_FILE."
causes="Likely causes: \$jobname or \$do_cd in a .latexmkrc, a command there"
causes+=" with an -output-directory or -jobname of its own, or a root_file"
causes+=" whose name does not end in .tex."

# GitHub decodes %25 in an annotation, so a % in a name has to be escaped
message="$found $causes"
echo "::error title=No PDF where it is expected::${message//%/%25}"
echo "$message" >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
