#!/bin/bash
# Summarize shard TSVs into markdown. Usage: summarize.sh <results-dir> <label>
# Prints the report on stdout; exits 1 if any formula failed, 0 if all passed.
# A failing `brew test` listed in known-test-failures.txt is reported apart and not counted.
# TSV columns: formula, install rc, poured (y|src|n), linkage rc, test rc, seconds, first error lines.
set -u
R="$1"; LABEL="$2"
KNOWN="${SURVEY_KNOWN:-$(dirname "$0")/known-test-failures.txt}"
known_reason() { [ -f "$KNOWN" ] && awk -F'\t' -v f="$1" '$0 !~ /^#/ && $1 == f { print $2; exit }' "$KNOWN"; }
total=0; bad=0; rows=""; known=""
for t in "$R"/shard-*.tsv; do
  [ -f "$t" ] || continue
  while IFS=$'\t' read -r f irc pour lrc trc _secs err; do
    [ -n "$f" ] || continue
    case "$err" in "skipped: shard deadline") continue ;; esac
    total=$((total + 1))
    why=""
    [ "$irc" != 0 ] && why="install failed (rc $irc)"
    [ -z "$why" ] && [ "$pour" != y ] && why="no Intelbrew bottle poured ($pour)"
    [ -z "$why" ] && [ "$lrc" != - ] && [ "$lrc" != 0 ] && why="linkage (rc $lrc)"
    if [ -z "$why" ] && [ "$trc" != - ] && [ "$trc" != 0 ]; then
      reason=$(known_reason "$f")
      if [ -n "$reason" ]; then
        known="$known- \`$f\`: $reason"$'\n'
      else
        why="brew test (rc $trc)"
      fi
    fi
    if [ -n "$why" ]; then
      bad=$((bad + 1))
      err="${err//|/\\|}"
      rows="$rows| \`$f\` | $why | ${err:0:200} |"$'\n'
    fi
  done < "$t"
done
echo "## Intelbrew nightly check: $LABEL"
echo
echo "Formulae checked: $total. Failed: $bad."
if [ -f "$R/version.txt" ]; then echo; echo '```'; cat "$R/version.txt"; echo '```'; fi
if [ -n "$known" ]; then
  echo
  echo "Known test problems, not counted as failures:"
  echo
  printf '%s' "$known"
fi
if [ "$bad" -gt 0 ]; then
  echo
  echo "| Formula | Problem | First error lines |"
  echo "|---|---|---|"
  printf '%s' "$rows"
  echo
  echo "Logs for each failure are in the run's artifact."
  exit 1
fi
[ "$total" -gt 0 ] || { echo; echo "No formulae were checked: the harness itself failed."; exit 1; }
exit 0
