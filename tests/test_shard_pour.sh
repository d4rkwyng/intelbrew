#!/bin/bash
# Tests for survey/pour.sh. Run: bash tests/test_shard_pour.sh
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
left() {  # left <name> <gone|kept> <setup commands, run inside a new prefix>
  local name="$1" want="$2" p="$t/prefix" got=kept
  rm -rf "$p" "$t/else"; mkdir -p "$p/Cellar" "$p/lib/node_modules/npm" "$t/else/npm"
  echo '{}' > "$p/lib/node_modules/npm/package.json"; echo '{}' > "$t/else/npm/package.json"
  mkdir -p "$p/lib/node_modules/other"
  (cd "$p" && eval "$3")
  clear_node_leftovers "$p/Cellar" > /dev/null
  [ -e "$p/lib/node_modules/npm/package.json" ] || got=gone
  [ -d "$p/lib/node_modules/other" ] || got="other package removed"
  [ -f "$t/else/npm/package.json" ] || got="removed through a symlink"
  if [ "$got" = "$want" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $name: want $want, got $got"; fi
}
left "npm left by an uninstalled node" gone ':'
left "node still installed" kept 'mkdir Cellar/node'
left "linked node@22 (files are symlinks)" kept 'mv lib/node_modules/npm/package.json Cellar/p.json; ln -s ../../../Cellar/p.json lib/node_modules/npm/package.json'
left "npm is a symlink" kept 'rm -r lib/node_modules/npm; ln -s "$t/else/npm" lib/node_modules/npm'
left "node_modules is a symlink" kept 'rm -r lib/node_modules; mkdir "$t/else/other"; ln -s "$t/else" lib/node_modules'
grep -A3 'clear_node_leftovers "$CELLAR"' "$here/survey/shard.sh" | grep -q 'brew install $F' ||
  { fail=$((fail + 1)); echo "FAIL: shard.sh does not clean up before each install"; }
echo "pour.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
