#!/usr/bin/env bash
# Compiles ROOT_FILE with latexmk. When TeX cannot find a file that a TeX
# Live package provides, reports the package in the job summary and sets the
# step output missing_packages=true. Otherwise, as Overleaf does, treats
# a PDF produced despite errors (a BibTeX or xdvipdfmx warning, a LaTeX
# error that does not stop the PDF from being written) as success, setting
# the step output compiled_with_errors=true instead of failing the job.
set -uo pipefail

# latexmk writes its outputs to the working directory, even for a root file
# in a subdirectory
log="$(basename "$ROOT_FILE" .tex).log"
pdf="$(basename "$ROOT_FILE" .tex).pdf"
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"
# Stop TeX wrapping log lines at 79 characters, so each error is on one line.
# BibTeX reads it too, and refuses to run at all ("3 is a bad bad") from its
# buffer size, 20000, upwards.
export max_print_line=10000

# Files TeX reported as missing in the log (a font name without an extension
# comes from XeTeX/LuaTeX, which look fonts up by name)
missing_files() {
  sed -nE \
    -e "s/.*LaTeX Error: File \`([^']+)' not found.*/\\1/p" \
    -e "s/.*I can't find file \`([^']+)'.*/\\1/p" \
    -e 's/.*Font \\?[^= ]+=\[([^]]+)\].* not loadable.*/\1/p' \
    -e 's/.*Font \\?[^= ]+=([^ :"[]+) .* not loadable: Metric.*/\1.tfm/p' \
    "$log" 2>/dev/null | sort -u
}

# TeX Live package containing that file, counting only files TeX could
# find: the name may include a directory (foo/bar.sty), and must match a file
# under a tree kpathsea searches (not doc/ or source/). A name without an
# extension (a font name from XeTeX/LuaTeX, a figure from \includegraphics,
# an \input file) matches only with an extension TeX adds for that kind of
# file, so a missing figure named logo is not taken for an Asymptote example.
provider() {
  local bare=0
  case "${1##*/}" in *.*) ;; *) bare=1 ;; esac
  tlmgr search --global --file "/$1" 2>/dev/null | awk -v f="/$1" -v bare=$bare '
    function ends_with(s, t) {
      return length(s) >= length(t) && substr(s, length(s) - length(t) + 1) == t
    }
    /^[^ \t].*:$/ { pkg = substr($0, 1, length($0) - 1); next }
    {
      path = "/" $1
      if (path !~ /^\/texmf-dist\/(tex|fonts|bibtex|makeindex|scripts|dvips)\//)
        next
      if (ends_with(path, f)) { print pkg; exit }
      if (!bare || !match(path, /\.[^.\/]*$/)) next
      ext = tolower(substr(path, RSTART + 1))
      if (ext !~ /^(tex|otf|ttf|ttc|pfb|pdf|png|jpe?g|eps|mps)$/) next
      if (ends_with(substr(path, 1, RSTART - 1), f)) { print pkg; exit }
    }'
}

# -f carries on past errors, as Overleaf does; without it latexmk stops at
# the first error, and a XeLaTeX build never reaches xdvipdfmx to write the
# PDF. latexmk still exits non-zero when anything went wrong.
latexmk "$ENGINE" -f -file-line-error -interaction=nonstopmode "$ROOT_FILE" \
  && exit 0

# A missing file that a TeX Live package provides fails the step, and the
# workflow regenerates the package list. Not where the list has just been
# regenerated (PACKAGE_LIST_REGENERATED=true): there the full TeX Live image
# has already had its chance, so the file is reported like any other error.
missing_package=false
for file in $(missing_files); do
  package=$(provider "$file")
  if [ -n "$package" ] && [ "${PACKAGE_LIST_REGENERATED:-}" != true ]; then
    echo "::warning::$file is missing; it is in the TeX Live package $package"
    echo "\`$file\` is missing; it is in the TeX Live package" \
      "\`$package\`." >> "$summary"
    missing_package=true
  elif [ -n "$package" ]; then
    echo "::error::$file is missing, although the TeX Live package" \
      "$package has it"
    echo "\`$file\` is missing, although the TeX Live package" \
      "\`$package\` has it." >> "$summary"
  else
    echo "::error::No TeX Live package provides $file"
    echo "No TeX Live package provides \`$file\`." >> "$summary"
  fi
done
if [ "$missing_package" = true ]; then
  # Tells the workflow to regenerate the package list
  echo "missing_packages=true" >> "${GITHUB_OUTPUT:-/dev/null}"
  exit 1
fi

# latexmk failed, but not on a missing TeX Live file, and still wrote a PDF
# (e.g. on a figure missing from the repository, a BibTeX "no citations"
# warning, an xdvipdfmx pdf_ref_obj error, or a LaTeX error that does not
# stop the PDF from being written). Overleaf ignores
# such errors as long as a PDF comes out, so publish this one too.
if [ -f "$pdf" ]; then
  echo "::warning::$ROOT_FILE compiled with errors; see the run-log artifact"
  echo "Compiled with errors; see the \`run-log\` artifact for details." \
    >> "$summary"
  echo "compiled_with_errors=true" >> "${GITHUB_OUTPUT:-/dev/null}"
  exit 0
fi

exit 1
