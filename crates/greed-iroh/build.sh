#!/usr/bin/env bash
# Builds the page devices from anywhere load (`web-page`) into
# target/web-page, or the folder given: static files, for any https server.
#
# Needs Rust with the wasm32-unknown-unknown target, wasm-bindgen of the
# version in Cargo.lock, wasm-opt, and a clang that targets wasm for ring
# (CC_wasm32_unknown_unknown).
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
target=${CARGO_TARGET_DIR:-$root/target}
out=${1:-$target/web-page}

cargo build --locked --manifest-path "$root/Cargo.toml" -p greed-iroh --lib --profile web \
  --target wasm32-unknown-unknown
mkdir -p "$out"
wasm-bindgen --target web --no-typescript --out-dir "$out" \
  "$target/wasm32-unknown-unknown/web/greed_iroh.wasm"
wasm-opt -Os "$out/greed_iroh_bg.wasm" -o "$out/greed_iroh_bg.wasm"
cp "$root"/runtime/plugins/web/page/* "$out"

# What Greed's own server says in a header, plus running wasm and reaching
# relays.
csp="default-src 'self'; script-src 'self' 'wasm-unsafe-eval'; connect-src 'self' https: wss:; \
img-src 'self' data: blob:; media-src 'self' blob:; base-uri 'none'; form-action 'none'"
sed -i.old "s|<meta charset=\"utf-8\">|&<meta http-equiv=\"Content-Security-Policy\" content=\"$csp\"><meta name=\"referrer\" content=\"no-referrer\">|" \
  "$out/index.html"
rm "$out/index.html.old"

# Browsers keep files for a while, so a new page could come with old
# scripts. Every build's files get addresses of their own.
version=$(cat "$out"/*.{html,js,css,wasm} | cksum | cut -d' ' -f1)
stamp=()
for file in "$out"/*.{js,css,wasm}; do
  name=${file##*/}
  # The service worker is known by its address, so it keeps it.
  [ "$name" = sw.js ] && continue
  stamp+=(-e "s/([\"'])(\\.\\/)?${name//./\\.}([\"'])/\\1\\2$name?v=$version\\3/g")
done
for file in "$out"/*.{html,js}; do
  sed -E "${stamp[@]}" "$file" >"$file.new"
  mv "$file.new" "$file"
done
echo "$out"
