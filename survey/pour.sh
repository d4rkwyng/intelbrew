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
