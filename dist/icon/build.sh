#!/usr/bin/env bash
# Makes every icon Greed ships from the purple master, greed-mark.png: the
# terracotta marks, the site's header icons, favicons and link preview, and
# the app icon for macOS and Linux. Run it again after changing a colour.
#
# Needs ImageMagick 7 (magick), a python3 with numpy and pillow ($PYTHON),
# and Source Serif 4's OpenType files in $SERIF (a folder) for the preview.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
python=${PYTHON:-python3}
serif=${SERIF:?set SERIF to a folder with SourceSerif4-Semibold.otf and SourceSerif4-Regular.otf}
assets=$root/site/assets
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

recolour() { "$python" -I "$here/recolour.py" "$here/greed-mark.png" "$1" "$2" "$3"; }

# For light backgrounds, for dark ones, and between the two for browser tabs.
recolour "$here/greed-mark-light.png" "#8A3815" "#D4703F"
recolour "$here/greed-mark-dark.png" "#B9572B" "#F2A77E"
recolour "$tmp/mid.png" "#9E4420" "#E0844F"

magick "$here/greed-mark-light.png" -resize 256x256 "$assets/icon-light.png"
magick "$here/greed-mark-dark.png" -resize 256x256 "$assets/icon-dark.png"

magick "$tmp/mid.png" -resize 64x64 "$assets/favicon-64.png"
cp "$assets/favicon-64.png" "$root/site/theme/favicon.png"
magick "$tmp/mid.png" -define icon:auto-resize=64,48,32,16 "$assets/favicon.ico"

# iOS rounds the corners itself.
magick -size 180x180 xc:"#F6F1E7" \( "$here/greed-mark-light.png" -trim +repage -resize 128x128 \) \
  -gravity center -composite "$assets/apple-touch-icon.png"

# The app icon on Apple's grid: an 824 px rounded square in a 1024 px canvas,
# a soft shadow under it, the mark about 600 px wide in the middle.
magick -size 1024x1024 xc:none \
  \( -size 1024x1024 xc:none -fill black -draw "roundrectangle 100,112 923,935 185,185" \
     -channel A -evaluate multiply 0.22 +channel -blur 0x14 \) -composite \
  \( -size 1024x1024 xc:none -fill "#F6F1E7" -draw "roundrectangle 100,100 923,923 185,185" \) -composite \
  \( "$here/greed-mark-light.png" -trim +repage -resize 600x600 \) -gravity center -composite \
  "$here/greed-app.png"
magick "$here/greed-app.png" -resize 512x512 "$here/greed-app-512.png"
magick "$here/greed-app.png" -resize 256x256 "$here/greed-app-256.png"

# The link preview.
magick -size 1200x630 xc:"#F6F1E7" \
  \( "$here/greed-mark-light.png" -trim +repage -resize 220x220 \) -gravity west -geometry +110+0 -composite \
  -gravity northwest -fill "#2B2420" -font "$serif/SourceSerif4-Semibold.otf" -pointsize 100 \
  -annotate +380+228 "Greed" \
  -fill "#6B5F55" -font "$serif/SourceSerif4-Regular.otf" -pointsize 30 \
  -annotate +384+372 "A modal text editor with a shell, notes, mail and agents." \
  -quality 90 "$assets/social.jpg"
