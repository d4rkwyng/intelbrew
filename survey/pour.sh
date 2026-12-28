# shellcheck shell=bash
# pour_of <formula> <install log> <cellar>: prints y (poured a bottle), src (built from source) or n.
# Sourced by shard.sh; tests/test_shard_pour.sh tests it directly.
# brew names the bottle in its "==> Pouring" line, but for a versioned formula it may print only
# the part before "@" (nightly 2026-12-24, brew 7.0.22: "==> Pouring postgresql" for
# postgresql@16, "==> Pouring php" for php@8.4). The keg's INSTALL_RECEIPT.json records
# poured_from_bottle for every formula, so that decides when the log line doesn't.
pour_of() {
  local F="$1" IL="$2" cellar="$3" rcpt
  if grep '^==> Pouring ' "$IL" | awk -v f="$F" 'index($3, f "-") == 1 { r = substr($3, length(f) + 1); sub(/^-+/, "", r); if (r ~ /^[0-9]/) ok = 1 } END { exit !ok }'; then
    echo y; return
  fi
  for rcpt in "$cellar/$F"/*/INSTALL_RECEIPT.json; do
    [ -f "$rcpt" ] || continue
    if grep -qE '"poured_from_bottle": *true' "$rcpt"; then echo y; return; fi
  done
  if grep -qE "Building from source|\./configure|cmake|No bottle available|must be built from source" "$IL"; then
    echo src
  else
    echo n
  fi
}
# clear_node_leftovers <cellar>: remove the npm that an uninstalled `node` left in the prefix.
# node copies npm to <prefix>/lib/node_modules/npm outside its keg, so `brew uninstall` and
# `brew autoremove` leave it. Installing node@22 or node@24 then fails at the link step (exit 1),
# which would count as a broken package. Removed only when node is not installed and the folder is
# that copy: a linked node@22 has symlinks there, and those stay.
clear_node_leftovers() {
  local cellar="$1" mods
  case "$cellar" in /*/Cellar) ;; *) return 0 ;; esac
  [ -d "$cellar" ] || return 0
  if [ -e "$cellar/node" ] || [ -L "$cellar/node" ]; then return 0; fi
  mods="${cellar%/Cellar}/lib/node_modules"
  if [ -L "$mods" ] || [ -L "$mods/npm" ] || [ -L "$mods/npm/package.json" ]; then return 0; fi
  [ -f "$mods/npm/package.json" ] || return 0
  rm -rf "$mods/npm"
  echo "removed npm left by an uninstalled node"
}
