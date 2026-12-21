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
# Then installs the caller's SYSTEM_PACKAGES (the system_packages input):
# apt package names separated by whitespace. Each is checked against apt's
# package name pattern before anything is installed, so the input cannot
# pass options to apt-get.
#
# Runs on the Ubuntu runner, where ttf-mscorefonts-installer is in
# multiverse; the full TeX Live image's Debian has it only in contrib, which
# is not enabled, so update_packages mounts the runner's copies into it
# instead (see SYSTEM_FONT_DIRS in build.yml).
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
# One file per cabinet (andale32.exe ... webdin32.exe), as the installer
# names them (its msfonts.info lists the rest of the faces)
core_fonts=(Andale_Mono Arial Arial_Black Comic_Sans_MS Courier_New Georgia
  Impact Times_New_Roman Trebuchet_MS Verdana Webdings)

packages=(fontconfig ghostscript)
if [[ ${SYSTEM_FONTS:-true} == true ]]; then
  packages+=(ttf-mscorefonts-installer fonts-inconsolata)
fi

# True when everything the install is for is in place
installed() {
  local font
  command -v gs > /dev/null || return 1
  [[ ${SYSTEM_FONTS:-true} == true ]] || return 0
  for font in "${core_fonts[@]}"; do
    [[ -f "$fonts_dir/$font.ttf" ]] || return 1
  done
  # grep's own output is discarded rather than -q, so it never closes the
  # pipe early and fc-list never gets SIGPIPE under pipefail
  fc-list 2> /dev/null | grep -i inconsolata > /dev/null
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
  if installed; then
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
    echo "::error::Installing system packages failed after $attempts" \
      "attempts"
    exit 1
  fi
  echo "::warning::Installing system packages failed (attempt $attempt of" \
    "$attempts); repairing dpkg and retrying"
  repair
  sleep $((attempt * 5))
done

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
