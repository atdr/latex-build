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
# Runs on the Ubuntu runner, where ttf-mscorefonts-installer is in
# multiverse; the full TeX Live image's Debian has it only in contrib, which
# is not enabled, so update_packages mounts the runner's copies into it
# instead (see SYSTEM_FONT_DIRS in build.yml).
set -euo pipefail

eula="msttcorefonts/accepted-mscorefonts-eula"
sudo debconf-set-selections <<< \
  "ttf-mscorefonts-installer $eula select true"

# The install fails now and then for reasons outside the document: while
# ttf-mscorefonts-installer fetches the font cabinets, Ubuntu's
# update-notifier removes a file from its partial/ directory twice, and
# update-notifier-common's postinst then dies with KeyError: 'paquets'
# (apt exits 100). A rerun passes, so retry, repairing dpkg in between.
fonts_dir=/usr/share/fonts/truetype/msttcorefonts
partial=/var/lib/update-notifier/package-data-downloads/partial

# True when everything the install is for is in place, even if apt reported
# an error (the failing step is update-notifier's, after the fonts landed)
installed() {
  [[ -f "$fonts_dir/Arial.ttf" ]] && command -v gs > /dev/null &&
    fc-list 2> /dev/null | grep -qi inconsolata
}

install_packages() {
  # sudo drops the environment by default, so pass DEBIAN_FRONTEND through
  # env rather than exporting it
  sudo env DEBIAN_FRONTEND=noninteractive apt-get update -q &&
    sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -q \
      --no-install-recommends fontconfig ghostscript \
      ttf-mscorefonts-installer fonts-inconsolata
}

attempts=3
for ((attempt = 1; attempt <= attempts; attempt++)); do
  if install_packages; then
    if ((attempt > 1)); then
      echo "::warning::Installing system packages needed $attempt attempts"
    fi
    exit 0
  fi
  if installed; then
    echo "::warning::apt-get failed on attempt $attempt, but the system" \
      "packages are installed"
    sudo dpkg --configure -a || true
    exit 0
  fi
  if ((attempt == attempts)); then
    break
  fi
  echo "::warning::Installing system packages failed (attempt $attempt of" \
    "$attempts); repairing dpkg and retrying"
  sudo rm -f "$partial"/* || true
  sudo dpkg --configure -a || true
  sleep $((attempt * 5))
done
echo "::error::Installing system packages failed after $attempts attempts"
exit 1

