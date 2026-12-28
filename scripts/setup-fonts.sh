#!/usr/bin/env bash
# Registers TeX Live's own fonts with fontconfig. TeX Live ships Inconsolata,
# Fira Sans, EB Garamond etc. as files under its own tree, not as system
# fonts, so fontconfig (which XeTeX and LuaTeX ask to resolve a font name)
# does not know about them until that tree is registered.
#
# Run after TeX Live is installed and on PATH, both on the runner (via sudo)
# and as root inside the full TeX Live image. Microsoft's core fonts come
# from install-system-packages.sh instead.
#
# Only the OpenType and TrueType trees: many fonts (FontAwesome, Lato,
# Source Code Pro) also ship as Type 1, and with the type1 tree registered
# XeTeX may pick the .pfb by name, which xdvipdfmx cannot embed
# ("pdf_ref_obj(): passed invalid object"). The full TeX Live image registers
# that tree itself, in a file of the same name, which this one replaces. When
# XeTeX cannot find a name it opens every font fontconfig knows, and looks up
# the .afm of each Type 1 one, so list-packages.sh would record them all.
set -euo pipefail

sudo=""
[ "$(id -u)" -eq 0 ] || sudo=sudo

root=$(kpsewhich -var-value TEXMFROOT)
$sudo mkdir -p /etc/fonts/conf.d
$sudo tee /etc/fonts/conf.d/09-texlive-fonts.conf > /dev/null <<EOF
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig>
  <dir>$root/texmf-dist/fonts/opentype</dir>
  <dir>$root/texmf-dist/fonts/truetype</dir>
</fontconfig>
EOF
# Without fc-cache, fontconfig scans the directories on first use instead
if command -v fc-cache > /dev/null; then
  $sudo fc-cache -f
fi
