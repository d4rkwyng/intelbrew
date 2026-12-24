#!/bin/bash
# Survey one shard of formulae. Usage: shard.sh <shard-index> <shard-count> <results-dir>
# Formula i is in shard (i mod shard-count). Used by the nightly check (one shard a night)
# and by full sweeps (every shard at once).
# Runs after a fresh Intelbrew install. Writes $R/shard-N.tsv and failing logs under $R/logs/.
set -u
SH="$1"; NS="$2"; R="$3"
mkdir -p "$R/logs"
TSV="$R/shard-$SH.tsv"
: > "$TSV"
START=$(date +%s)
DEADLINE="${SURVEY_DEADLINE:-19200}"   # stop starting new formulae after this many seconds (default 320 min)

ZL() {
  env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" TERM=xterm SHELL=/bin/zsh /bin/zsh -l -c \
    "export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1; $1"
}

kill_tree() {
  local p="$1" c
  for c in $(pgrep -P "$p" 2>/dev/null); do kill_tree "$c"; done
  kill -9 "$p" 2>/dev/null
}

# guard <seconds> <logfile> <command-string>; returns command rc, or 124 on timeout
guard() {
  local lim="$1" log="$2" cmd="$3" pid t=0
  ZL "$cmd" > "$log" 2>&1 < /dev/null &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$t" -ge "$lim" ]; then
      kill_tree "$pid"; wait "$pid" 2>/dev/null
      echo "SURVEY: killed after ${lim}s" >> "$log"
      return 124
    fi
    sleep 1; t=$((t + 1))
  done
  wait "$pid"
}

n=0
while IFS= read -r F; do
  [ -n "$F" ] || continue
  i=$n; n=$((n + 1))
  [ $((i % NS)) -eq "$SH" ] || continue
  now=$(date +%s)
  if [ $((now - START)) -ge "$DEADLINE" ]; then
    printf '%s\t-\t-\t-\t-\t0\tskipped: shard deadline\n' "$F" >> "$TSV"
    continue
  fi
  IL="$R/logs/$F.install.log"; LL="$R/logs/$F.linkage.log"; TL="$R/logs/$F.test.log"
  t0=$(date +%s)
  guard 1200 "$IL" "brew install $F"; irc=$?
  secs=$(( $(date +%s) - t0 ))
  if grep '^==> Pouring ' "$IL" | awk -v f="$F" 'index($3, f "-") == 1 { r = substr($3, length(f) + 1); sub(/^-+/, "", r); if (r ~ /^[0-9]/) ok = 1 } END { exit !ok }'; then pour=y
  elif grep -qE "Building from source|\./configure|cmake|No bottle available|must be built from source" "$IL"; then pour=src
  else pour=n; fi
  lrc=-; trc=-
  if [ "$irc" -eq 0 ]; then
    guard 300 "$LL" "brew linkage --test $F"; lrc=$?
    guard 1200 "$TL.deps" "brew install --only-dependencies --include-test $F"
    guard 300 "$TL" "brew test $F"; trc=$?
    cat "$TL.deps" "$TL" > "$TL.all" 2>/dev/null; mv "$TL.all" "$TL"; rm -f "$TL.deps"
  fi
  fl=$(grep -E "Error:|Warning:|post_install|Could not symlink|Permission denied" "$IL" | head -3 | tr '\t\r\n' '   ' | cut -c1-400)
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$F" "$irc" "$pour" "$lrc" "$trc" "$secs" "$fl" >> "$TSV"
  # keep only failing logs, truncated
  bad=0
  [ "$irc" -ne 0 ] || [ "$pour" != y ] && bad=1
  [ "$lrc" != - ] && [ "$lrc" -ne 0 ] && bad=1
  [ "$trc" != - ] && [ "$trc" -ne 0 ] && bad=1
  if [ "$bad" -eq 1 ]; then
    for f in "$IL" "$LL" "$TL"; do
      [ -f "$f" ] && { tail -n 200 "$f" > "$f.tmp"; mv "$f.tmp" "$f"; }
    done
  else
    rm -f "$IL" "$LL" "$TL"
  fi
  guard 600 /dev/null "brew uninstall --ignore-dependencies $F; brew autoremove"
  echo "[$(date +%H:%M:%S)] $F irc=$irc pour=$pour lrc=$lrc trc=$trc ${secs}s"
done < survey/formulae.txt
echo "shard $SH done"
