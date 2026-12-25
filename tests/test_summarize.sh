#!/bin/bash
# survey/summarize.sh: a known brew test failure is listed but not counted; anything else still fails.
set -u
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $1"; fi; }
printf '# note\nkn\tworks by hand\n' > "$T/known.txt"
# shellcheck disable=SC2034  # out and rc are read inside ok's eval
run() { mkdir -p "$T/r"; printf '%b' "$1" > "$T/r/shard-0.tsv"; out=$(SURVEY_KNOWN="$T/known.txt" bash survey/summarize.sh "$T/r" t); rc=$?; }
run 'good\t0\ty\t0\t0\t5\t\nkn\t0\ty\t0\t1\t5\t\n'
ok "known test failure passes the run" '[ "$rc" = 0 ]'
ok "it is not counted" '[[ "$out" == *"checked: 2. Failed: 0."* ]]'
ok "its reason is shown" '[[ "$out" == *"- \`kn\`: works by hand"* ]]'
run 'other\t0\ty\t0\t1\t5\t\n'
ok "an unlisted test failure fails the run" '[ "$rc" = 1 ] && [[ "$out" == *"| \`other\` | brew test (rc 1) |"* ]]'
for row in 'kn\t1\ty\t-\t-\t5\t\n' 'kn\t0\tn\t0\t1\t5\t\n' 'kn\t0\ty\t1\t1\t5\t\n'; do
  run "$row"; ok "install, bottle and linkage problems still count ($row)" '[ "$rc" = 1 ] && [[ "$out" == *"Failed: 1."* ]]'
done
run 'good\t0\ty\t0\t0\t5\t\n'
ok "a clean run prints no known section" '[ "$rc" = 0 ] && [[ "$out" != *"Known test problems"* ]]'
ok "every shipped entry has a reason" '! grep -v "^#" survey/known-test-failures.txt | grep -qvE "^[^[:space:]]+	.+"'
echo "$pass passed, $fail failed"; [ "$fail" = 0 ]
