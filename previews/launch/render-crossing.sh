#!/usr/bin/env bash
# Render the silent 3.5-second crossing insert for the 30 fps launch edit.
set -euo pipefail
cd "$(dirname "$0")"
stage="$(mktemp -d)"
trap 'rm -rf -- "$stage"' EXIT
c++ -O2 -std=c++17 render_plate.cpp -o "$stage/render" -lEGL -lGLESv2
ffmpeg -v error -i public/crossing.jpg -frames:v 1 -c:v ppm "$stage/plate.ppm"
"$stage/render" crossing.frag 0 105 "$stage/plate.ppm" 30 |
    ffmpeg -v error -f rawvideo -pixel_format rgb24 -video_size 1280x720 -framerate 30 -i - \
        -vf 'vflip,scale=out_color_matrix=bt709' -an -c:v libx264 -preset fast -crf 16 \
        -pix_fmt yuv420p -colorspace bt709 -color_primaries bt709 -color_trc bt709 \
        -movflags +faststart "$stage/crossing.mp4"
install -m 644 "$stage/crossing.mp4" public/crossing.mp4
