#!/bin/bash
# Tests for survey/pour.sh (pour_of). Run: bash tests/test_shard_pour.sh
set -u
here="$(cd "$(dirname "$0")/.." && pwd)"
. "$here/survey/pour.sh"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
pass=0; fail=0
check() {  # check <name> <expected> <formula> <log text> [receipt json]
  local name="$1" want="$2" F="$3" log="$4" rcpt="${5:-}" got
  rm -rf "$t/cellar"; mkdir -p "$t/cellar"
  printf '%b' "$log" > "$t/il"
  if [ -n "$rcpt" ]; then mkdir -p "$t/cellar/$F/1.0"; printf '%s' "$rcpt" > "$t/cellar/$F/1.0/INSTALL_RECEIPT.json"; fi
  got="$(pour_of "$F" "$t/il" "$t/cellar")"
  if [ "$got" = "$want" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $name: want $want, got $got"; fi
}
check "plain formula pour line" y jq '==> Pouring jq--1.8.1.sonoma.bottle.tar.gz\n'
check "versioned formula, short pour line, poured receipt" y postgresql@16 \
  '==> Pouring icu4c\n==> Pouring postgresql\n' '{"poured_from_bottle": true}'
check "versioned formula, compact receipt" y php@8.4 '==> Pouring php\n' '{"poured_from_bottle":true,"x":1}'
check "dependency pour only does not count" n php@8.4 '==> Pouring apr--1.7.6.sonoma.bottle.tar.gz\n'
check "source build" src foo '==> Building from source\n' '{"poured_from_bottle": false}'
check "receipt says not poured, no source marker" n foo '==> Pouring foobar--1.0.sonoma.bottle.tar.gz\n' '{"poured_from_bottle": false}'
check "other formula with same prefix does not count" n jq '==> Pouring jq-lsp--0.1.sonoma.bottle.tar.gz\n'
echo "pour_of: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
