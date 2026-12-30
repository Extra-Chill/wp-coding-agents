#!/bin/bash
# Release retention shared by the two automated restart paths. Snapshot only
# completed generations before installing; never collect an in-flight install.
# Keep the pre-upgrade current generation as a rollback, and keep legacy npm
# files outside .releases (they may have consumers naming the old path).
_roadie_release_prune_candidates() {
  local prefix="$1" bin="$2" path current
  current="$(readlink "$prefix/bin/$bin" 2>/dev/null || true)"
  for path in "$prefix/.releases/"*; do
    [ -f "$path/.verified" ] || continue
    case "$current" in ../.releases/"${path##*/}"/bin/*) continue ;; esac
    printf '%s\n' "$path"
  done
}

_roadie_prune_releases() {
  local prefix="$1" bin="$2" candidates="$3" path current
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    current="$(readlink "$prefix/bin/$bin" 2>/dev/null || true)"
    case "$current" in ../.releases/"${path##*/}"/bin/*) continue ;; esac
    [ -f "$path/.verified" ] && rm -rf -- "$path"
  done <<< "$candidates"
  return 0
}
