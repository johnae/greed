#!/usr/bin/env bash
# Records the front page's story, laptop and phone, into target/media/phone:
# the laptop's window (laptop, back), the phone's page (phone). Needs what
# ../record.sh needs, and node and chromium. compose.mjs makes the video.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
media=$(dirname "$here")
root=$(cd "$media/../.." && pwd)
out=$root/target/media/phone
. "$media/scratch.sh"
cargo build -q -p greed-editor --manifest-path "$root/Cargo.toml"

scratch=$(mktemp -d -p /tmp greed-demo.XXXXXX)
phone=""
cleanup() {
  if [ -n "$phone" ]; then
    kill "$phone" 2>/dev/null || true
    wait "$phone" 2>/dev/null || true
  fi
  scratch_stop "$scratch"
  # Half a recording says what went wrong.
  for half in laptop back; do
    if [ -d "$scratch/$half" ]; then
      mv "$scratch/$half" "$out/"
    fi
  done
  rm -rf "$scratch"
}
trap cleanup EXIT

scratch_fill "$scratch" shop
cp "$here/phone.luau" "$scratch/profile/config/"
cp "$here"/*.demo "$scratch/"

scratch_vars "$scratch"
vars+=(USER=sam GREED_RUN_DIR="$scratch/run")
greed() {
  (cd "$scratch/home/shop" && env -i "${vars[@]}" \
    "$root/target/debug/greed" --profile "$scratch/profile" "$@")
}

rm -rf "$out"
mkdir -p "$out"
env -u LD_LIBRARY_PATH node "$here/phone.mjs" "$out/phone" "http://127.0.0.1:17676/#pair=demo" "$scratch/gone" &
phone=$!
greed --record "$scratch/laptop.demo"
touch "$scratch/gone"
mv "$scratch/laptop" "$out/laptop"
wait "$phone"
phone=""
greed --record "$scratch/back.demo"
mv "$scratch/back" "$out/back"
