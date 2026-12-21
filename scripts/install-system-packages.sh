#!/usr/bin/env bash
# Installs system packages that Overleaf provides but TeX Live does not:
#
# - Ghostscript: xdvipdfmx converts EPS figures by running TeX Live's
#   rungs, which runs the system gs (see setup-rungs.sh); without it the
#   image is dropped and xdvipdfmx fails with "pdf_ref_obj(): passed
#   invalid object".
# - Microsoft's core fonts (Arial, Times New Roman, etc.), which fontspec
#   documents load by name;
# - Inconsolata: TeX Live's copy is the zi4 variant, whose family name is
#   "Inconsolatazi4", so \setmonofont{Inconsolata} finds only this one.
#
# SYSTEM_FONTS=false (the system_fonts input) leaves out both sets of fonts.
# Ghostscript is always installed: EPS figures need it under every engine.
#
# The core fonts are downloaded from SourceForge, the least reliable download
# in the build. With CORE_FONTS_CACHE set to a directory (which build.yml
# restores with actions/cache), they are copied from there when it holds the
# whole set, without that download. Otherwise the downloaded fonts are copied
# to it once all of them are in place, and the step output core_fonts_cached
# is set to true, so that an incomplete set is never saved.
#
# Then installs the caller's SYSTEM_PACKAGES (the system_packages input):
# apt package names separated by whitespace. Each is checked against apt's
# package name pattern before anything is installed, so the input cannot
# pass options to apt-get.
#
# Runs on the Ubuntu runner, where ttf-mscorefonts-installer is in
# multiverse; the full TeX Live image's Debian has it only in contrib, which
# is not enabled, so update_packages mounts a copy of the runner's fonts into
# it instead (see "List packages the document uses" in build.yml).
set -euo pipefail

# Debian policy's package name: lower case letters, digits, + - and ., at
# least two characters, starting with a letter or digit. It may not end
# with -, which apt-get install reads as a request to remove the package
name_pattern='^[a-z0-9][a-z0-9+.-]*[a-z0-9+.]$'
read -r -d '' -a extra_packages <<< "${SYSTEM_PACKAGES:-}" || true
for package in "${extra_packages[@]}"; do
  if [[ ! $package =~ $name_pattern ]]; then
    echo "::error::system_packages: \"$package\" is not an apt package" \
      "name (it must match $name_pattern)"
    exit 1
  fi
done

eula="msttcorefonts/accepted-mscorefonts-eula"
sudo debconf-set-selections <<< \
  "ttf-mscorefonts-installer $eula select true"

# The install fails now and then for reasons outside the document: while
# ttf-mscorefonts-installer fetches the font cabinets, Ubuntu's
# update-notifier removes a file from its partial/ directory twice, and
# update-notifier-common's postinst then dies with KeyError: 'paquets'
# (apt exits 100). A rerun passes, so retry, repairing dpkg in between.
#
# A plain second "apt-get install" would see the package as already
# installed and skip its postinst, which is what downloads the fonts, so a
# retry could pass with fonts still missing. A retry therefore reinstalls
# the package after clearing update-notifier's download state for it, and an
# attempt only counts when apt succeeded and every font is really there.
fonts_dir=${MSCOREFONTS_DIR:-/usr/share/fonts/truetype/msttcorefonts}
state=/var/lib/update-notifier/package-data-downloads
# Every face, as the installer names them (its msfonts.info)
core_fonts=(Andale_Mono Arial Arial_Black Arial_Bold Arial_Bold_Italic
  Arial_Italic Comic_Sans_MS Comic_Sans_MS_Bold Courier_New Courier_New_Bold
  Courier_New_Bold_Italic Courier_New_Italic Georgia Georgia_Bold
  Georgia_Bold_Italic Georgia_Italic Impact Times_New_Roman
  Times_New_Roman_Bold Times_New_Roman_Bold_Italic Times_New_Roman_Italic
  Trebuchet_MS Trebuchet_MS_Bold Trebuchet_MS_Bold_Italic
  Trebuchet_MS_Italic Verdana Verdana_Bold Verdana_Bold_Italic
  Verdana_Italic Webdings)

system_fonts=${SYSTEM_FONTS:-true}
cache=${CORE_FONTS_CACHE:-}

# Prints the core fonts that DIR lacks, separated by spaces
missing_core_fonts() {
  local font missing=()
  for font in "${core_fonts[@]}"; do
    # -s: a truncated copy can leave an empty file
    [[ -s "$1/$font.ttf" ]] || missing+=("$font")
  done
  echo "${missing[*]}"
}

packages=(fontconfig ghostscript)
cached=false
if [[ $system_fonts == true ]]; then
  if [[ -n $cache && -d $cache && -z $(missing_core_fonts "$cache") ]]; then
    echo "Using the cached core fonts"
    sudo mkdir -p "$fonts_dir"
    # Keeps the installer's links from Microsoft's file names (arial.ttf)
    sudo cp -R "$cache/." "$fonts_dir/"
    cached=true
  else
    packages+=(ttf-mscorefonts-installer)
  fi
  packages+=(fonts-inconsolata)
fi

# Prints what the install is for and is not in place; nothing when done
missing() {
  local fonts
  command -v gs > /dev/null || echo "Ghostscript"
  [[ $system_fonts == true ]] || return 0
  # grep's own output is discarded rather than -q, so it never closes the
  # pipe early and fc-list never gets SIGPIPE under pipefail
  fc-list 2> /dev/null | grep -i inconsolata > /dev/null ||
    echo "Inconsolata"
  fonts=$(missing_core_fonts "$fonts_dir")
  [[ -z $fonts ]] || echo "Microsoft's core fonts ($fonts)"
}

install_packages() {
  local reinstall=()
  if (($1 > 1)); then
    reinstall=(--reinstall)
  fi
  # sudo drops the environment by default, so pass DEBIAN_FRONTEND through
  # env rather than exporting it
  sudo env DEBIAN_FRONTEND=noninteractive apt-get update -q &&
    sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -q \
      --no-install-recommends "${reinstall[@]}" "${packages[@]}"
}

repair() {
  # Leftovers of the failed download, and the record that it ran
  sudo find "$state/partial" -mindepth 1 -delete || true
  sudo find "$state" -maxdepth 1 -type f -name '*mscorefonts*' -delete ||
    true
  sudo dpkg --configure -a || true
}

attempts=3
for ((attempt = 1; attempt <= attempts; attempt++)); do
  if install_packages "$attempt"; then
    apt_ok=true
  else
    apt_ok=false
  fi
  absent=$(missing)
  if [[ -z $absent ]]; then
    if [[ $apt_ok == false ]]; then
      echo "::warning::apt-get failed on attempt $attempt, but the system" \
        "packages are installed"
      sudo dpkg --configure -a || true
    elif ((attempt > 1)); then
      echo "::warning::Installing system packages needed $attempt attempts"
    fi
    break
  fi
  if ((attempt == attempts)); then
    message="Installing system packages failed after $attempts attempts."
    message+=" Missing: ${absent//$'\n'/, }."
    if [[ $absent == *"core fonts"* ]]; then
      message+=" The core fonts are downloaded from SourceForge, which may be"
      message+=" unavailable: run the job again later, or set system_fonts to"
      message+=" false if the document does not use them."
    fi
    echo "::error::$message"
    exit 1
  fi
  echo "::warning::Installing system packages failed (attempt $attempt of" \
    "$attempts); repairing dpkg and retrying"
  repair
  sleep $((attempt * 5))
done

if [[ -n $cache && $system_fonts == true && $cached == false ]]; then
  # Only reached with every core font in place. The fonts are installed by
  # now, so a copy that fails costs later builds the download, not this one
  if rm -rf "$cache" && cp -R "$fonts_dir" "$cache"; then
    echo "core_fonts_cached=true" >> "${GITHUB_OUTPUT:-/dev/null}"
  else
    echo "::warning::The core fonts could not be copied for the cache"
  fi
fi

if ((${#extra_packages[@]} > 0)); then
  echo "Installing system_packages: ${extra_packages[*]}"
  # apt-get update has already run above
  if ! sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -q \
    --no-install-recommends --no-remove "${extra_packages[@]}"; then
    echo "::error::Installing system_packages failed:" \
      "${extra_packages[*]}"
    exit 1
  fi
fi
