#!/usr/bin/env bash
# Run inside a full TeX Live install. Compiles ROOT_FILE, then rewrites
# PACKAGE_LIST with the TeX Live packages providing every file TeX and its
# tools read, every format loaded, and every program latexmk ran, under a
# header line naming the release and engine, e.g.
# "# TeX Live 2019, engine -xelatex".
set -uo pipefail

list=${PACKAGE_LIST:-texlive-packages.txt}
pdf="$(basename "$ROOT_FILE" .tex).pdf"
aux="$(basename "$ROOT_FILE" .tex).aux"
nlo="$(basename "$ROOT_FILE" .tex).nlo"
# The same default rules as in compile.sh
latexmkrc="$(dirname "$0")/latexmkrc"

# Scratch files go outside the caller's checkout, where one of theirs could
# share a name; the trap removes them however the script ends
scratch=$(mktemp -d) || {
  echo "::error::Could not create a scratch directory."
  exit 1
}
trap 'rm -rf "$scratch"' EXIT

"$(dirname "$0")/setup-fonts.sh"

options=()
if [ "${SHELL_ESCAPE:-}" = true ]; then
  options=(-shell-escape)
  # The document may run programs from the caller's system_packages, whose
  # names install-system-packages.sh has checked. This image is Debian rather
  # than the runner's Ubuntu, so a package it lacks only warns, and each is
  # installed on its own for the others not to fail with it.
  read -ra system_packages <<< "$(tr -s '[:space:]' ' ' \
    <<< "${SYSTEM_PACKAGES:-}")"
  [ "${#system_packages[@]}" -eq 0 ] || apt-get update -q || true
  for package in ${system_packages[@]+"${system_packages[@]}"}; do
    DEBIAN_FRONTEND=noninteractive apt-get install -yq \
      --no-install-recommends "$package" \
      || echo "::warning::Could not install $package in the full TeX Live" \
        "image, so the package list may lack what the document uses with it"
  done
fi

# A PDF from the checkout must not pass for the traced compile's own, nor
# latexmk's record of an earlier build stop it (see compile.sh). Removed this
# early, they are not among the files kept below, so those that the untraced
# compile writes are cleaned up; latexmk -C does not do that for every name.
rm -f -- "$pdf" "${pdf%.pdf}.fdb_latexmk"

# Compile once untraced, so that building any missing format (which reads
# every installed language's hyphenation patterns) is not recorded. Then
# remove everything that made, since a document can run a program only while
# the program's output is missing. In reverse order, a directory comes after
# what is in it. The fonts Metafont builds go to a cache of their own, for the
# traced compile to build them again: they are outside the checkout, and TeX
# starts Metafont only for a font its cache lacks. Formats and other caches
# are not kept there, and stay.
paths() { find . -path ./.git -prune -o -print0 | LC_ALL=C sort -z; }
paths > "$scratch/before"
VARTEXFONTS="$scratch/fonts" \
  latexmk "$ENGINE" -r "$latexmkrc" -f -interaction=nonstopmode \
  ${options[@]+"${options[@]}"} "$ROOT_FILE" > /dev/null 2>&1
latexmk -r "$latexmkrc" -C "$ROOT_FILE" > /dev/null 2>&1
paths | LC_ALL=C comm -z -13 "$scratch/before" - | LC_ALL=C sort -rz \
  | xargs -0r rm -df --

# Record each TeX Live program that starts from here on, whichever program
# or shell command starts it: a wrapper for each, found first in PATH, logs
# its name and runs the real one
bin=$(kpsewhich -var-value SELFAUTOLOC)
mkdir "$scratch/bin"
cat > "$scratch/wrapper" << EOF
#!/bin/sh
echo "\${0##*/}" >> "$scratch/programs"
exec "$bin/\${0##*/}" "\$@"
EOF
chmod +x "$scratch/wrapper"
for program in "$bin"/*; do
  ln -s "$scratch/wrapper" "$scratch/bin/${program##*/}"
done
path=$PATH
PATH="$scratch/bin:$PATH"

# kpathsea logs every file it finds, including fonts XeTeX and xdvipdfmx
# load, which latexmk's .fls record of TeX's own reads omits. -f carries on
# past errors, as Overleaf does (see compile.sh).
KPATHSEA_DEBUG=32 latexmk "$ENGINE" -r "$latexmkrc" -f -recorder \
  -file-line-error -interaction=nonstopmode \
  ${options[@]+"${options[@]}"} "$ROOT_FILE" \
  > "$scratch/latexmk.out" 2> "$scratch/kpathsea.log"
status=$?
PATH=$path
# Show the build output without the kpathsea debug lines
cat "$scratch/latexmk.out"
grep -v '^kdebug:' "$scratch/kpathsea.log" >&2 || true
# Errors that still left a PDF are tolerated, as in compile.sh; the list is
# still complete, since everything the build read is recorded
if [ ! -f "$pdf" ]; then
  # As in compile.sh, the output may be somewhere else. The list would then
  # lack packages, since the .fls and .aux files are read from here.
  if [ $status -eq 0 ] || [ ! -f "${pdf%.pdf}.log" ]; then
    "$(dirname "$0")/report-no-pdf.sh"
  fi
  [ $status -ne 0 ] || status=1
  exit $status
fi

root=$(kpsewhich -var-value TEXMFROOT)
arch=$(basename "$bin")
fls="$(basename "$ROOT_FILE" .tex).fls"

{
  # Files read from the TeX Live tree, relative to its root
  sed -n "s|^INPUT $root/||p" "$fls"
  grep -o "$root/[^ ]*" "$scratch/kpathsea.log" \
    | cut -c $((${#root} + 2))- || true
  # Formats, which TeX Live builds at install time rather than shipping
  { cat "$fls"; tr ' ' '\n' < "$scratch/kpathsea.log"; } \
    | sed -nE 's|^(INPUT )?/.*/([^/]+)\.fmt$|format \2|p'
  # Programs latexmk ran (rule names such as xelatex, "biber main"), and
  # latexmk itself. latexmk prints its messages to stderr, with or without a
  # "Latexmk: " prefix depending on its version.
  cat "$scratch/latexmk.out" "$scratch/kpathsea.log" | sed -nE \
    "s/^(Latexmk: )?Run number [0-9]+ of rule '([^ ']+).*/bin\/$arch\/\2/p"
  echo "bin/$arch/latexmk"
  # Programs that build a font, which the wrappers do not see: the mktexpk and
  # mktextfm scripts look in their own directory before PATH
  cat "$scratch/latexmk.out" "$scratch/kpathsea.log" | sed -nE \
    "s/.*mktex(pk|tfm): Running ([^ ]+) .*/bin\/$arch\/\2/p"
  # Programs that ran, those started through shell escape included
  sed "s|^|bin/$arch/|" "$scratch/programs"
} | sort -u > "$scratch/used.txt"

# Those scripts then pack the bitmaps with gftopk, without a message
if grep -qxE "bin/$arch/(mf|mf-nowin|hbf2gf)" "$scratch/used.txt"; then
  echo "bin/$arch/gftopk" >> "$scratch/used.txt"
fi

# latexmk names a custom dependency's rule after its file extensions, not the
# program it runs, so find those programs by what the document writes and
# reads. That holds for a rule in the document's own latexmkrc too. With the
# glossaries package the .aux names the style file for makeglossaries, which
# runs xindy for an .xdy one and otherwise makeindex. nomencl writes a .nlo
# for makeindex, and TeX Live's index styles are makeindex's as well.
if grep -qF '\@istfilename' "$aux" 2>/dev/null; then
  echo "bin/$arch/makeglossaries" >> "$scratch/used.txt"
  if grep -qE '\\@istfilename *\{[^}]*\.xdy\}' "$aux"; then
    echo "bin/$arch/xindy" >> "$scratch/used.txt"
  else
    echo "bin/$arch/makeindex" >> "$scratch/used.txt"
  fi
fi
if [ -f "$nlo" ] \
  || grep -qE '^texmf-dist/makeindex/.*\.ist$' "$scratch/used.txt"; then
  echo "bin/$arch/makeindex" >> "$scratch/used.txt"
fi

# Owner of each file, binary (package.arch counts as package) and format
awk '
  /^name / {
    pkg = $2
    sub(/\.[^.]*-(linux|darwin|freebsd|solaris|netbsd|cygwin)$/, "", pkg)
    next
  }
  /^(runfiles|binfiles)/ { files = 1; next }
  /^execute AddFormat/ {
    for (i = 3; i <= NF; i++)
      if ($i ~ /^name=/) print "format " substr($i, 6) "\t" pkg
  }
  /^[^ ]/ { files = 0 }
  files && /^ / { print $1 "\t" pkg }
' "$root/tlpkg/texlive.tlpdb" > "$scratch/owners.txt"

packages=$(
  awk -F'\t' 'NR == FNR { used[$0] = 1; next } ($1 in used) { print $2 }' \
    "$scratch/used.txt" "$scratch/owners.txt" | sort -u
)

# What the list is for, which build.yml compares with each run's own, since
# package names differ between releases and each engine runs its own program
year=$("$(dirname "$0")/texlive-year.sh") || exit 1
generated_for="# TeX Live $year, engine $ENGINE"
[ "${SHELL_ESCAPE:-}" != true ] || generated_for="$generated_for, shell escape"

{
  # Keep the file's comment header, but for the line naming what it was
  # generated for, which is rewritten
  if [ -f "$list" ]; then
    sed -n '/^#/p' "$list" \
      | grep -vE '^# TeX Live [0-9]{4}, engine [^ ,]+(, shell escape)?$' \
      || true
  else
    echo "# TeX Live packages to install (tlmgr package names);" \
      "\`#\` starts a comment."
    echo "# Generated by atdr/latex-build (scripts/list-packages.sh)."
  fi
  echo "$generated_for"
  echo "$packages"
} > "$list.new"
mv "$list.new" "$list"
cat "$list"
