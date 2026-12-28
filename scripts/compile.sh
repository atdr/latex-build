#!/usr/bin/env bash
# Compiles ROOT_FILE with latexmk. When the build lacks a file or program
# that a TeX Live package provides, or a font fontspec could not find (which
# may be in one), reports it in the job summary and sets the step output
# missing_packages=true. Otherwise, as Overleaf does, treats
# a PDF produced despite errors (a BibTeX or xdvipdfmx warning, a LaTeX
# error that does not stop the PDF from being written) as success, setting
# the step output compiled_with_errors=true instead of failing the job.
# A build that succeeds without writing the PDF where it is expected fails.
set -uo pipefail

# latexmk writes its outputs to the working directory, even for a root file
# in a subdirectory
log="$(basename "$ROOT_FILE" .tex).log"
pdf="$(basename "$ROOT_FILE" .tex).pdf"
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"
# latexmk's own output, where a program it could not run is reported
out=$(mktemp "${RUNNER_TEMP:-/tmp}/latexmk.XXXXXX")
# Stop TeX wrapping log lines at 79 characters, so each error is on one line.
# BibTeX reads it too, and refuses to run at all ("3 is a bad bad") from its
# buffer size, 20000, upwards.
export max_print_line=10000

# Files TeX reported as missing in the log (a font name without an extension
# comes from XeTeX/LuaTeX, which look fonts up by name), and BibTeX styles
# and databases it could not open that are not in the repository
missing_files() {
  {
    sed -nE \
      -e "s/.*LaTeX Error: File \`([^']+)' not found.*/\\1/p" \
      -e "s/.*I can't find file \`([^']+)'.*/\\1/p" \
      -e 's/.*Font \\?[^= ]+=\[([^]]+)\].* not loadable.*/\1/p' \
      -e 's/.*Font \\?[^= ]+=([^ :"[]+) .* not loadable: Metric.*/\1.tfm/p' \
      "$log" 2>/dev/null
    # BibTeX writes each .blg beside its .aux, which can be in a subdirectory
    # (chapterbib's chapters/one.blg)
    find . -name .git -prune -o -name '*.blg' -type f -print0 \
      | xargs -0 -r sed -nE \
        "s/^I couldn't open (style|database) file (.+)$/\2/p" 2>/dev/null \
      | while IFS= read -r file; do
        [ -e "$file" ] || echo "$file"
      done
  } | sort -u
}

# Fonts fontspec could not find by name, one per line. The message starts on
# the error line (after "./file.tex:N: " with -file-line-error) or on a
# "(fontspec)" continuation line.
missing_fonts() {
  local prefix='(.*fontspec Error: |\(fontspec\) +)'
  sed -nE "s/^${prefix}The font \"([^\"]+)\" cannot be found.*/\\2/p" \
    "$log" 2>/dev/null | sort -u
}

# Programs latexmk could not run: the shell's "biber: not found" (dash) or
# "biber: command not found" (bash), or Perl's "Can't exec "biber"". For one
# the document runs through shell escape, the shell's message can follow what
# TeX has already written on that line. The scripts that build a font from its
# Metafont source name themselves instead of the shell, and only the programs
# that list-packages.sh records for them count: they also try others.
missing_programs() {
  sed -nE \
    -e 's/^([a-z]*sh: (line )?[0-9]+: )?([^ :]+): (command )?not found$/\3/p' \
    -e 's/.*[^a-z][a-z]*sh: (line )?[0-9]+: ([^ :]+): (command )?not found$/\2/p' \
    -e 's/.*mktex(pk|tfm): .*[0-9]+: (mf|gftopk): .*not found$/\2/p' \
    -e "s/^Can't exec \"([^\"]+)\".*/\\1/p" \
    "$out" 2>/dev/null | sort -u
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

# TeX Live package containing that program, from its bin/<platform>/ file;
# the package is named after the program's package plus the platform
# (biber.x86_64-linux), so the platform is dropped.
program_provider() {
  tlmgr search --global --file "/$1" 2>/dev/null | awk -v f="/$1" '
    function ends_with(s, t) {
      return length(s) >= length(t) && substr(s, length(s) - length(t) + 1) == t
    }
    /^[^ \t].*:$/ { pkg = substr($0, 1, length($0) - 1); next }
    $1 ~ /^bin\/[^\/]+\// && ends_with("/" $1, f) {
      sub(/\.[^.]+$/, "", pkg); print pkg; exit
    }'
}

regenerated() { [ "${PACKAGE_LIST_REGENERATED:-}" = true ]; }

# latexmk can succeed and still write no PDF here, where it is published from,
# such as when the document's .latexmkrc gives it another name
expect_pdf() {
  [ ! -f "$pdf" ] || return 0
  "$(dirname "$0")/report-no-pdf.sh"
  exit 1
}

# Reports what is missing (in Markdown, for the summary) and the TeX Live
# package that provides it, if any. Outside update_packages, one that a
# package provides fails the step, and the workflow regenerates the package
# list. Not where the list has just been regenerated
# (PACKAGE_LIST_REGENERATED=true): there the full TeX Live image has already
# had its chance, so it is reported like any other error.
missing_package=false
report() {
  local what=$1 package=$2
  # At the start of a sentence, and without Markdown for the annotation
  local start=${what/#the /The }
  local plain=${what//\`/} plain_start=${start//\`/}
  if [ -n "$package" ] && ! regenerated; then
    echo "::warning::$plain_start is missing; it is in the TeX Live" \
      "package $package"
    echo "$start is missing; it is in the TeX Live package \`$package\`." \
      >> "$summary"
    missing_package=true
  elif [ -n "$package" ]; then
    echo "::error::$plain_start is missing, although the TeX Live package" \
      "$package has it"
    echo "$start is missing, although the TeX Live package \`$package\`" \
      "has it." >> "$summary"
  else
    echo "::error::No TeX Live package provides $plain"
    echo "No TeX Live package provides $what." >> "$summary"
  fi
}

# Fails the step if report found a missing package, telling the workflow to
# regenerate the package list
hand_over() {
  [ "$missing_package" = true ] || return 0
  echo "missing_packages=true" >> "${GITHUB_OUTPUT:-/dev/null}"
  exit 1
}

# A PDF from the checkout must not pass for this build's own: below, one that
# exists after an error is published. If it is a symlink, only the link goes,
# where TeX would write over the file it names. latexmk's record of an earlier
# build goes too: recent versions do not run TeX again where that build had
# errors and nothing has changed since, even though the PDF is gone.
rm -f -- "$pdf" "${pdf%.pdf}.fdb_latexmk"

# -f carries on past errors, as Overleaf does; without it latexmk stops at
# the first error, and a XeLaTeX build never reaches xdvipdfmx to write the
# PDF. latexmk still exits non-zero when anything went wrong.
# latexmkrc adds Overleaf's rules for glossaries and nomenclature, and keeps
# the output in the working directory.
options=()
[ "${SHELL_ESCAPE:-}" != true ] || options=(-shell-escape)
if latexmk "$ENGINE" -r "$(dirname "$0")/latexmkrc" -f -file-line-error \
  -interaction=nonstopmode ${options[@]+"${options[@]}"} "$ROOT_FILE" 2>&1 \
  | tee "$out"; then
  if [ "${SHELL_ESCAPE:-}" != true ]; then
    expect_pdf
    exit 0
  fi
  # TeX does not notice when a program the document runs is missing, and the
  # shell may leave an empty file in place of its output. A document can also
  # try programs it does not need, so one that no package has only warns.
  for program in $(missing_programs); do
    package=$(program_provider "$program")
    if [ -n "$package" ]; then
      report "the program \`$program\`" "$package"
    else
      echo "::warning::The document ran the program $program, which is not" \
        "installed. If it needs it, add its package to system_packages."
    fi
  done
  hand_over
  expect_pdf
  exit 0
fi

for file in $(missing_files); do
  report "\`$file\`" "$(provider "$file")"
done
for program in $(missing_programs); do
  report "the program \`$program\`" "$(program_provider "$program")"
done
# A font is looked up by its family name, which names no file, so only the
# full TeX Live image can tell whether a package has it. If none does, the
# regenerated list matches the committed one, and the PDF is published.
while IFS= read -r font; do
  [ -n "$font" ] || continue
  if regenerated; then
    echo "::error::The font \"$font\" cannot be found"
    echo "The font \"$font\" cannot be found." >> "$summary"
  else
    echo "::warning::The font \"$font\" cannot be found; regenerating the" \
      "package list in case a TeX Live package has it"
    echo "The font \"$font\" cannot be found; regenerating the package" \
      "list in case a TeX Live package has it." >> "$summary"
    missing_package=true
  fi
done < <(missing_fonts)
hand_over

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

# TeX always starts a log, so without one the output is somewhere else, and
# the errors in it were not seen above
[ -f "$log" ] || expect_pdf
exit 1
