# The scratch home a recording runs Greed in, for the scripts that record:
# sourced, with `root` (the repository) and `media` (site/media) set.

# Fills the scratch folder `$1`: the demo profile's config, its home, and the
# sample projects named after it (like shop) in that home, so paths show as
# ~/shop. Each is a repository, as real projects are: its root is the
# project's.
scratch_fill() {
  local scratch=$1 project
  shift
  cp -r "$media/profile" "$scratch/profile"
  cp -r "$media/home" "$scratch/home"
  for project in "$@"; do
    cp -r "$media/$project" "$scratch/home/$project"
    git -C "$scratch/home/$project" init -q -b main
    git -C "$scratch/home/$project" add -A
    git -C "$scratch/home/$project" -c user.name=demo -c user.email=demo@greed.rs \
      commit -q -m "$project"
  done
}

# Sets `vars` to the environment Greed runs with in the scratch folder `$1`,
# for `env -i`: nothing of this machine, a home of its own, and only the
# variables programs and the GPU need. Its programs come first, like a
# kubectl with a cluster of its own.
scratch_vars() {
  local var
  vars=(HOME="$1/home" SHELL="$(command -v bash)" LANG=C.UTF-8 TERM=xterm-256color
    PATH="$1/home/shop/bin:$PATH")
  for var in LD_LIBRARY_PATH VK_ICD_FILENAMES VK_DRIVER_FILES; do
    if [ -n "${!var:-}" ]; then
      vars+=("$var=${!var}")
    fi
  done
}

# Stops what a recording in the scratch folder `$1` started and left running,
# like the sessions it started: the processes whose home is the scratch one
# (Linux's /proc says).
scratch_stop() {
  local pid
  if [ -d /proc ]; then
    for pid in $(pgrep -f "$root/target/debug/greed" || true); do
      if tr '\0' '\n' <"/proc/$pid/environ" 2>/dev/null | grep -qx "HOME=$1/home"; then
        kill "$pid" 2>/dev/null || true
      fi
    done
  fi
}
