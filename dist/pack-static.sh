#!/usr/bin/env bash
# Packs the static greed in `result`, as `nix build .#static` leaves it, and
# what runs beside it into target/packages/NAME.tar.gz. `greed ssh` unpacks
# it for other machines (crates/greed-editor/src/install.rs).
set -euo pipefail
name=$1
folder=target/packages/$name
mkdir -p "$folder/bin"
for program in greed greed-mail greed-matrix greed-mattermost greed-iroh; do
  cp "result/bin/$program" "$folder/bin/"
done
cp LICENSE README.md THIRD-PARTY.md "$folder/"
"$folder/bin/greed" --version
tar -C target/packages -czf "$folder.tar.gz" "$name"
