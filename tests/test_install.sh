#!/bin/bash
# Offline tests for install.sh. Never touches the real HOME, Homebrew or network:
# each case gets a temp HOME and prefix, stub uname/sw_vers/sysctl/xcode-select/
# pkgutil/sudo/brew on PATH, and a git wrapper that logs and runs real git against
# temp repos (the core fork, upstream core, the brew fork and upstream brew URLs are
# rewritten to local bare repos with url.insteadOf).
#
#   bash tests/test_install.sh
# shellcheck disable=SC2016  # single-quoted $VARs are expanded by child shells
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
INSTALL="$HERE/../install.sh"
REAL_GIT="$(PATH=/usr/bin:/bin command -v git)"
FORK_URL="https://github.com/d4rkwyng/intelbrew-core"
UPSTREAM_URL="https://github.com/Homebrew/homebrew-core"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/intelbrew-test.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT
pass=0; fail=0; failed_names=()

# ---- shared fixtures: the "fork" bare repo -----------------------------------
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$ROOT/gitconfig"
"$REAL_GIT" config --file "$GIT_CONFIG_GLOBAL" user.name test
"$REAL_GIT" config --file "$GIT_CONFIG_GLOBAL" user.email test@example.invalid
"$REAL_GIT" config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
"$REAL_GIT" config --file "$GIT_CONFIG_GLOBAL" advice.detachedHead false
"$REAL_GIT" config --file "$GIT_CONFIG_GLOBAL" url."file://$ROOT/fork.git".insteadOf "$FORK_URL"
"$REAL_GIT" config --file "$GIT_CONFIG_GLOBAL" url."file://$ROOT/upstream.git".insteadOf "$UPSTREAM_URL"
"$REAL_GIT" init -q "$ROOT/forksrc"
echo one >"$ROOT/forksrc/Formula.rb"
"$REAL_GIT" -C "$ROOT/forksrc" add Formula.rb
"$REAL_GIT" -C "$ROOT/forksrc" commit -qm "upstream commit"
"$REAL_GIT" clone -q --bare "$ROOT/forksrc" "$ROOT/upstream.git"
echo two >>"$ROOT/forksrc/Formula.rb"
"$REAL_GIT" -C "$ROOT/forksrc" commit -qam "intelbrew bottle blocks"
"$REAL_GIT" clone -q --bare "$ROOT/forksrc" "$ROOT/fork.git"
FORK_MAIN="$("$REAL_GIT" -C "$ROOT/fork.git" rev-parse main)"

# ---- stubs ---------------------------------------------------------------------
STUBS="$ROOT/stubs"; mkdir -p "$STUBS"
cat >"$STUBS/uname" <<'S'
#!/bin/bash
case "${1:-}" in -s) echo Darwin ;; -m) echo "${STUB_ARCH:-x86_64}" ;; *) echo Darwin ;; esac
S
cat >"$STUBS/sw_vers" <<'S'
#!/bin/bash
[[ "${1:-}" == -productVersion ]] && echo "${STUB_MACOS:-15.3.1}"
S
cat >"$STUBS/sysctl" <<'S'
#!/bin/bash
[[ "${1:-}" == -n ]] && shift
case "${1:-}" in
  sysctl.proc_translated) echo "${STUB_TRANSLATED:-0}" ;;
  hw.optional.arm64) [[ -n "${STUB_ARM64_HW:-}" ]] && echo "$STUB_ARM64_HW" || exit 1 ;;
  hw.model) echo "${STUB_MODEL:-MacPro6,1}" ;;
  machdep.cpu.features) echo "${STUB_FEATURES:-FPU VME SSE3 PCLMULQDQ SSSE3 CX16 SSE4.1 SSE4.2 POPCNT AES XSAVE AVX F16C}" ;;
  *) exit 1 ;;
esac
S
cat >"$STUBS/xcode-select" <<'S'
#!/bin/bash
[[ "${STUB_CLT:-yes}" == yes ]] || exit 2
echo "${STUB_XCODE_SELECT:-/usr/bin}"    # any existing directory stands in for /Library/Developer/CommandLineTools
S
cat >"$STUBS/pkgutil" <<'S'
#!/bin/bash
[[ "${STUB_PKGUTIL:-no}" == yes ]] || exit 1
echo "package-id: com.apple.pkg.CLTools_Executables"
S
cat >"$STUBS/sudo" <<'S'
#!/bin/bash
echo "sudo $*" >>"$STUB_LOG"; echo "sudo must not be called in tests" >&2; exit 1
S
# curl is only used to fetch Homebrew's uninstaller ([U]); never touch the network.
# STUB_CURL=fail: download fails; otherwise writes a fake uninstaller that, like the
# real one, reads its own y/N answer from stdin, exits 1 on "no", and with --path P
# removes P/bin/brew and P/Homebrew.
cat >"$STUBS/curl" <<'S'
#!/bin/bash
echo "curl $*" >>"$STUB_LOG"
[[ -z "${STUB_EAT_STDIN:-}" ]] || cat >>"$STUB_LOG.stdin"
[[ "${STUB_CURL:-ok}" != fail ]] || { echo "curl: (6) stub: could not resolve host" >&2; exit 6; }
out=""
while [[ $# -gt 0 ]]; do [[ "$1" == -o ]] && { out="$2"; shift; }; shift; done
[[ -n "$out" ]] || { echo "curl stub: no -o" >&2; exit 2; }
cat >"$out" <<'U'
echo "uninstaller $*" >>"$STUB_LOG"
[[ "$1" == --path && -n "$2" ]] || exit 2
read -r reply || true
[[ "$reply" == [yY]* ]] || { echo "Aborting." >&2; exit 1; }
rm -rf "$2/bin/brew" "$2/Homebrew"
U
S
# stat: STUB_OWNER=<user> makes `stat -f %Su <path>` print that user (a dir owned by
# someone else; the tests can't chown). id: STUB_GROUPS="<groups>" replaces `id -Gn`.
cat >"$STUBS/stat" <<'S'
#!/bin/bash
if [[ -n "${STUB_OWNER:-}" && "$1 $2" == "-f %Su" ]]; then echo "$STUB_OWNER"; exit 0; fi
# STUB_OWNERS=<file of "<path><TAB><user>" lines>: per-path owners (first match wins).
if [[ -n "${STUB_OWNERS:-}" && "$1 $2" == "-f %Su" ]]; then
  u="$(awk -F'\t' -v p="$3" '$1 == p { print $2; exit }' "$STUB_OWNERS")"; [[ -z "$u" ]] || { echo "$u"; exit 0; }
fi
exec /usr/bin/stat "$@"
S
cat >"$STUBS/id" <<'S'
#!/bin/bash
if [[ -n "${STUB_GROUPS:-}" && "${1:-}" == "-Gn" ]]; then echo "$STUB_GROUPS"; exit 0; fi
exec /usr/bin/id "$@"
S
cat >"$STUBS/dsmemberutil" <<'S'
#!/bin/bash
# STUB_GROUPS (admin in it or not) or STUB_DSMEMBER=yes|no decides; else the real one.
m="${STUB_DSMEMBER:-}"
[[ -n "$m" || -z "${STUB_GROUPS:-}" ]] || { [[ " $STUB_GROUPS " == *" admin "* ]] && m=yes || m=no; }
[[ -n "$m" ]] || exec /usr/sbin/dsmemberutil "$@"
[[ "$m" == yes ]] && echo "user is a member of the group" || echo "user is not a member of the group"
S
cat >"$STUBS/git" <<S
#!/bin/bash
echo "git \$*" >>"\$STUB_LOG"
[[ -z "\${STUB_EAT_STDIN:-}" ]] || cat >>"\$STUB_LOG.stdin"
# STUB_GIT_FAIL=<text>: any git call whose arguments contain <text> fails (offline, say).
if [[ -n "\${STUB_GIT_FAIL:-}" && " \$* " == *"\$STUB_GIT_FAIL"* ]]; then echo "fatal: stub: \$STUB_GIT_FAIL failed" >&2; exit 128; fi
exec "$REAL_GIT" "\$@"
S
cat >"$STUBS/brew-impl" <<S
#!/bin/bash
echo "brew \$* [API=\${HOMEBREW_NO_INSTALL_FROM_API:-} REMOTE=\${HOMEBREW_CORE_GIT_REMOTE:-}]" >>"\$STUB_LOG"
[[ -z "\${STUB_EAT_STDIN:-}" ]] || cat >>"\$STUB_LOG.stdin"
core="\$INTELBREW_PREFIX/Homebrew/Library/Taps/homebrew/homebrew-core"
case "\$*" in
  "--repository homebrew/core") echo "\$core" ;;
  --repository) echo "\$INTELBREW_PREFIX/Homebrew" ;;
  "info --json=v2 --installed")
    if [[ -n "\${STUB_INFO_JSON:-}" ]]; then cat "\$STUB_INFO_JSON"; else echo '{"formulae":[],"casks":[]}'; fi ;;
  "tap homebrew/core")
    if [[ -n "\${STUB_TAP_UNBORN:-}" ]]; then   # a .git with origin and no commit
      "$REAL_GIT" init -q "\$core" && "$REAL_GIT" -C "\$core" remote add origin "\$HOMEBREW_CORE_GIT_REMOTE"; exit 0
    fi
    # like Tap#install: --origin=origin, whatever clone.defaultRemoteName says
    "$REAL_GIT" clone -q --origin origin "\${HOMEBREW_CORE_GIT_REMOTE}" "\$core" || exit 1
    [[ -z "\${STUB_TAP_ORIGIN:-}" ]] || "$REAL_GIT" -C "\$core" remote set-url origin "\$STUB_TAP_ORIGIN" ;;
  "tap homebrew/cask")
    [[ "\${STUB_CASK_TAP:-ok}" != fail ]] || { echo "Error: stub: could not clone homebrew/cask" >&2; exit 1; }
    "$REAL_GIT" init -q "\$(dirname "\$core")/homebrew-cask" ;;
  update)
    echo "brewenv BREW_GIT_REMOTE=\${HOMEBREW_BREW_GIT_REMOTE:-}" >>"\$STUB_LOG"
    echo "updatecfg brew=\$("$REAL_GIT" -C "\$INTELBREW_PREFIX/Homebrew" config --local --get maintenance.autoDetach) core=\$("$REAL_GIT" -C "\$core" config --local --get gc.autoDetach)" >>"\$STUB_LOG"
    # cmd/update.sh: a non-default HOMEBREW_BREW_GIT_REMOTE becomes brew's origin.
    if [[ -n "\${HOMEBREW_BREW_GIT_REMOTE:-}" && "\$HOMEBREW_BREW_GIT_REMOTE" != https://github.com/Homebrew/brew ]]; then
      "$REAL_GIT" -C "\$INTELBREW_PREFIX/Homebrew" config remote.origin.url "\$HOMEBREW_BREW_GIT_REMOTE"
    fi
    [[ -z "\${STUB_UPDATE_BREW_REF:-}" ]] || "$REAL_GIT" -C "\$INTELBREW_PREFIX/Homebrew" checkout -q --force "\$STUB_UPDATE_BREW_REF"
    [[ -z "\${STUB_UPDATE_ORIGIN:-}" ]] || "$REAL_GIT" -C "\$core" remote set-url origin "\$STUB_UPDATE_ORIGIN"
    # STUB_UPDATE_FAIL=1: like brew update when a tap can't be fetched (Homebrew.failed): exit 1.
    [[ -z "\${STUB_UPDATE_FAIL:-}" ]] || { echo "Error: Fetching /tmp/tap failed!" >&2; exit 1; } ;;
  "install expat")
    [[ "\${STUB_EXPAT:-ok}" != fail ]] || { echo "Error: stub: could not install expat" >&2; exit 1; }
    mkdir -p "\$INTELBREW_PREFIX/opt/expat" ;;
  *) echo "brew stub: unhandled: \$*" >&2; exit 1 ;;
esac
S
# fish stand-in for the installer's probes: like fish, it reads every conf.d/*.fish at
# startup, login or not (the installer's three lines are plain `export` lines).
cat >"$STUBS/fish" <<'S'
#!/bin/bash
for f in "${XDG_CONFIG_HOME:-$HOME/.config}"/fish/conf.d/*.fish; do [[ -e "$f" ]] && . "$f"; done
[[ "${1:-}" == -lc || "${1:-}" == -c ]] || exit 2
eval "$2"
S
chmod +x "$STUBS"/*

# ---- Homebrew/brew: upstream and the Intelbrew fork ------------------------------
# upstream: releases 7.0.10, 7.0.11 (lightweight tags, like Homebrew's). The fork starts
# as a copy (main stays old, as a GitHub fork's does), then carries `intelbrew` = 7.0.11 +
# the banner patch, and its OWN tag 7.0.11 on that commit.
BREW_UP_URL="https://github.com/Homebrew/brew"
BREW_FORK="https://github.com/d4rkwyng/brew"
"$REAL_GIT" config --file "$GIT_CONFIG_GLOBAL" url."file://$ROOT/brewfork.git".insteadOf "$BREW_FORK"
"$REAL_GIT" config --file "$GIT_CONFIG_GLOBAL" url."file://$ROOT/brewup.git".insteadOf "$BREW_UP_URL"
"$REAL_GIT" init -q "$ROOT/brewsrc"
mkdir -p "$ROOT/brewsrc/bin"; cp "$STUBS/brew-impl" "$ROOT/brewsrc/bin/brew"
echo "7.0.10" >"$ROOT/brewsrc/VERSION"
"$REAL_GIT" -C "$ROOT/brewsrc" add -A; "$REAL_GIT" -C "$ROOT/brewsrc" commit -qm "brew 7.0.10"
"$REAL_GIT" -C "$ROOT/brewsrc" tag 7.0.10
"$REAL_GIT" clone -q --bare "$ROOT/brewsrc" "$ROOT/brewfork.git"      # fork: main + 7.0.10
echo "7.0.11" >"$ROOT/brewsrc/VERSION"
"$REAL_GIT" -C "$ROOT/brewsrc" commit -qam "brew 7.0.11"; "$REAL_GIT" -C "$ROOT/brewsrc" tag 7.0.11
"$REAL_GIT" clone -q --bare "$ROOT/brewsrc" "$ROOT/brewup.git"
"$REAL_GIT" -C "$ROOT/brewsrc" checkout -q -b intelbrew
echo "intelbrew banner patch" >"$ROOT/brewsrc/PATCH"
"$REAL_GIT" -C "$ROOT/brewsrc" add PATCH; "$REAL_GIT" -C "$ROOT/brewsrc" commit -qm "Intelbrew banner"
"$REAL_GIT" -C "$ROOT/brewsrc" push -q "$ROOT/brewfork.git" intelbrew "intelbrew:refs/tags/7.0.11"
BREW_UP_TAG="$("$REAL_GIT" -C "$ROOT/brewup.git" rev-parse 7.0.11)"
BREW_FORK_TAG="$("$REAL_GIT" -C "$ROOT/brewfork.git" rev-parse 7.0.11)"
BREW_FORK_MAIN="$("$REAL_GIT" -C "$ROOT/brewfork.git" rev-parse main)"
# The real fork's default branch is `intelbrew` (its `main` is a stale mirror).
"$REAL_GIT" -C "$ROOT/brewfork.git" symbolic-ref HEAD refs/heads/intelbrew

# ---- harness ---------------------------------------------------------------------
new_case() {   # fresh HOME + prefix for one test case; sets T, H, P, LOG
  T="$(mktemp -d "$ROOT/case.XXXXXX")"
  H="$T/home"; P="$T/prefix"; LOG="$T/calls.log"
  mkdir -p "$H" "$P"; : >"$LOG"
  INSTALL_ARGS=()
}
run_install() {  # run_install [extra env...]; output in $OUT, status in $RC
  OUT="$(env -i PATH="$STUBS:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$H" SHELL="${SH:-/bin/zsh}" \
    TMPDIR="$T" INTELBREW_PREFIX="$P" INTELBREW_YES=1 STUB_LOG="$LOG" USER="$(id -un)" INTELBREW_STAT="$STUBS/stat" \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" "$@" \
    /bin/bash "$INSTALL" ${INSTALL_ARGS[@]+"${INSTALL_ARGS[@]}"} </dev/null 2>&1)"
  RC=$?
}
make_existing() {  # existing /usr/local-style install; $1 = core origin or "none"
  # $2 = Homebrew/brew: fork (default: the fork at its 7.0.11, i.e. set up), upstream
  # (upstream at 7.0.11), bare (git init, no origin), or any URL (upstream's tree, that origin)
  mkdir -p "$P/bin"
  case "${2:-fork}" in
    fork)     "$REAL_GIT" clone -q "$BREW_FORK" "$P/Homebrew"
              "$REAL_GIT" -C "$P/Homebrew" checkout -q --force -B stable refs/tags/7.0.11 ;;
    upstream) "$REAL_GIT" clone -q "$BREW_UP_URL" "$P/Homebrew"
              "$REAL_GIT" -C "$P/Homebrew" checkout -q --force -B stable refs/tags/7.0.11 ;;
    bare)     mkdir -p "$P/Homebrew/bin"; "$REAL_GIT" init -q "$P/Homebrew"
              cp "$STUBS/brew-impl" "$P/Homebrew/bin/brew" ;;
    *)        "$REAL_GIT" clone -q "$BREW_UP_URL" "$P/Homebrew"
              "$REAL_GIT" -C "$P/Homebrew" checkout -q --force -B stable refs/tags/7.0.11
              "$REAL_GIT" -C "$P/Homebrew" remote set-url origin "$2" ;;
  esac
  ln -s ../Homebrew/bin/brew "$P/bin/brew"
  if [[ "$1" != none ]]; then
    local core="$P/Homebrew/Library/Taps/homebrew/homebrew-core"
    "$REAL_GIT" clone -q "file://$ROOT/upstream.git" "$core"
    "$REAL_GIT" -C "$core" remote set-url origin "$1"
  fi
  # An install the installer already set up has git's auto-maintenance in the foreground
  # (NO_DETACH_CFG=1: one that predates that setting).
  if [[ "${NO_DETACH_CFG:-0}" != 1 ]]; then
    local r
    for r in "$P/Homebrew" "$P/Homebrew/Library/Taps/homebrew/homebrew-core"; do
      [[ -d "$r/.git" ]] || continue
      "$REAL_GIT" -C "$r" config maintenance.autoDetach false
      "$REAL_GIT" -C "$r" config gc.autoDetach false
    done
  fi
}
core_dir() { echo "$P/Homebrew/Library/Taps/homebrew/homebrew-core"; }
snapshot() { (cd "$T" && find home prefix -type f -o -type l | sort | while read -r f; do
  printf '%s ' "$f"; if [[ -L "$f" ]]; then readlink "$f"; else cksum <"$f"; fi; done
  "$REAL_GIT" -C "$(core_dir)" config --get remote.origin.url 2>/dev/null
  "$REAL_GIT" -C "$(core_dir)" rev-parse HEAD 2>/dev/null
  "$REAL_GIT" -C "$P/Homebrew" config --get remote.origin.url 2>/dev/null
  "$REAL_GIT" -C "$P/Homebrew" rev-parse HEAD 2>/dev/null
  "$REAL_GIT" -C "$P/Homebrew" tag --list 2>/dev/null); }

CASE=""; case_ok=1
start() { CASE="$1"; case_ok=1; new_case; }
check() {  # check "<description>" <command...>
  local d="$1"; shift
  if ! "$@"; then
    case_ok=0; printf '  FAIL [%s] %s\n' "$CASE" "$d"
  fi
}
finish() {
  if (( case_ok )); then pass=$((pass + 1)); printf 'ok   %s\n' "$CASE"
  else fail=$((fail + 1)); failed_names+=("$CASE"); printf 'FAIL %s\n--- output ---\n%s\n--------------\n' "$CASE" "$OUT"
  fi
}
count() { grep -c -E "$1" "$2" 2>/dev/null || true; }
# all_canonical VAR LINE FILE: every (uncommented) VAR= line in FILE is LINE, indent aside
all_canonical() {
  [[ "$(grep -E "^[[:blank:]]*(export[[:blank:]]+)?$1=" "$3" | sed -E 's/^[[:blank:]]*//' | grep -cvxF -- "$2")" == 0 ]]
}
has() { grep -q -F -- "$1" <<<"$OUT"; }
not_has() { ! has "$1"; }
logged() { grep -q -F -- "$1" "$LOG"; }
not_logged() { ! logged "$1"; }
remote_is() { [[ "$("$REAL_GIT" -C "$(core_dir)" config --get remote.origin.url)" == "$1" ]]; }
no_backups() { [[ -z "$(find "$H" -name '*.intelbrew-backup-*')" ]]; }

LINE_REMOTE="export HOMEBREW_CORE_GIT_REMOTE=\"$FORK_URL\""
LINE_API="export HOMEBREW_NO_INSTALL_FROM_API=1"
LINE_BREW="export HOMEBREW_BREW_GIT_REMOTE=\"$BREW_FORK\""
ALL3="$LINE_API
$LINE_REMOTE
$LINE_BREW"
brew_origin() { "$REAL_GIT" -C "$P/Homebrew" config --get remote.origin.url; }
brew_head() { "$REAL_GIT" -C "$P/Homebrew" rev-parse HEAD; }
brew_at_fork_tag() { [[ "$(brew_origin)" == "$BREW_FORK" && "$(brew_head)" == "$BREW_FORK_TAG" &&
  "$("$REAL_GIT" -C "$P/Homebrew" symbolic-ref --short HEAD)" == stable ]]; }
CUR_ENV=(HOMEBREW_CORE_GIT_REMOTE="$FORK_URL" HOMEBREW_NO_INSTALL_FROM_API=1 HOMEBREW_BREW_GIT_REMOTE="$BREW_FORK")

# ---- cases ---------------------------------------------------------------------
start "fresh Mac, zsh: installs, taps fork, writes .zshenv"
run_install
check "exit 0" test "$RC" -eq 0
check "brew symlink" test -L "$P/bin/brew"
check "brew cloned from the fork" logged "git clone --origin origin --config core.autocrlf=false $BREW_FORK $P/Homebrew"
check "brew at the fork's release tag, branch stable" brew_at_fork_tag
check "not upstream's 7.0.11" test "$(brew_head)" != "$BREW_UP_TAG"
check "plan names the tag" has "and check out its newest release tag 7.0.11"
check "verified brew" has "Verified: Homebrew/brew origin is $BREW_FORK, at release 7.0.11"
check "brew update env has the fork" grep -qx "brewenv BREW_GIT_REMOTE=$BREW_FORK" "$LOG"
check ".zshenv has brew remote once" test "$(count '^export HOMEBREW_BREW_GIT_REMOTE=' "$H/.zshenv")" = 1
check ".zshenv exact brew line" grep -qxF "$LINE_BREW" "$H/.zshenv"
check "non-login zsh sees brew remote" test "$(env -i HOME="$H" zsh -c 'printf %s "$HOMEBREW_BREW_GIT_REMOTE"')" = "$BREW_FORK"
check "tap ran with env" logged "brew tap homebrew/core [API=1 REMOTE=$FORK_URL]"
check "core origin is fork" remote_is "$FORK_URL"
check "brew update ran" logged "brew update"
check ".zshenv has remote once" test "$(count '^export HOMEBREW_CORE_GIT_REMOTE=' "$H/.zshenv")" = 1
check ".zshenv has api once" test "$(count '^export HOMEBREW_NO_INSTALL_FROM_API=1$' "$H/.zshenv")" = 1
check ".zshenv exact remote line" grep -qxF "$LINE_REMOTE" "$H/.zshenv"
check "no .zprofile created" test ! -e "$H/.zprofile"
# The real-world bug: a NON-login zsh (tmux, IDE terminals) never read .zprofile.
check "non-login zsh sees remote" test "$(env -i HOME="$H" zsh -c 'printf %s "$HOMEBREW_CORE_GIT_REMOTE"')" = "$FORK_URL"
check "non-login zsh sees api" test "$(env -i HOME="$H" zsh -c 'printf %s "$HOMEBREW_NO_INSTALL_FROM_API"')" = 1
check "installer checked non-login shell" has "a new nonlogin zsh shell sees all three settings"
check "no .zshrc created" test ! -e "$H/.zshrc"
check "no sudo" bash -c "! grep -q '^sudo' '$LOG'"
before="$(snapshot)"; : >"$LOG"
run_install
check "re-run: exit 0" test "$RC" -eq 0
check "re-run: says nothing to change" has "Nothing to change"
check "re-run: no tree change" test "$before" = "$(snapshot)"
check "re-run: no tap/update" bash -c "! grep -qE '^brew (tap|update)' '$LOG'"
check "re-run: no backups" no_backups
finish

start "existing install, duplicate lines in .zprofile and stale .zshrc line"
make_existing "$FORK_URL"
cat >"$H/.zprofile" <<P
# >>> intelbrew >>>
eval "\$(/usr/local/bin/brew shellenv)"
export HOMEBREW_NO_INSTALL_FROM_API=1
export HOMEBREW_CORE_GIT_REMOTE=$FORK_URL
# <<< intelbrew <<<
export PATH="\$HOME/bin:\$PATH"
export HOMEBREW_CORE_GIT_REMOTE=https://github.com/someone/else
export HOMEBREW_CORE_GIT_REMOTE=$FORK_URL
  HOMEBREW_NO_INSTALL_FROM_API=1
# export HOMEBREW_CORE_GIT_REMOTE=commented-out-stays
P
printf 'alias ll="ls -l"\nexport HOMEBREW_CORE_GIT_REMOTE=https://github.com/Homebrew/homebrew-core\n' >"$H/.zshrc"
cp "$H/.zprofile" "$T/zprofile.orig"
run_install
check "exit 0" test "$RC" -eq 0
# duplicates are rewritten, never deleted (a deleted one could empty an if/else branch)
check "every remote line is the fork" all_canonical HOMEBREW_CORE_GIT_REMOTE "$LINE_REMOTE" "$H/.zprofile"
check "remote lines kept (3 + 1 commented)" test "$(count 'HOMEBREW_CORE_GIT_REMOTE=' "$H/.zprofile")" = 4
check "every api line canonical" all_canonical HOMEBREW_NO_INSTALL_FROM_API "$LINE_API" "$H/.zprofile"
check "commented line untouched" grep -qxF "# export HOMEBREW_CORE_GIT_REMOTE=commented-out-stays" "$H/.zprofile"
# shellcheck disable=SC2016  # literal $HOME/$PATH text is intended
check "other lines kept" grep -qxF 'export PATH="$HOME/bin:$PATH"' "$H/.zprofile"
check "no extra block appended" test "$(count '^# >>> intelbrew >>>' "$H/.zprofile")" = 1
check ".zshrc stale value replaced" grep -qxF "$LINE_REMOTE" "$H/.zshrc"
check ".zshrc alias kept" grep -qxF 'alias ll="ls -l"' "$H/.zshrc"
check ".zprofile backup = original" bash -c "cmp -s '$T/zprofile.orig' '$H'/.zprofile.intelbrew-backup-*"
check "core untouched (already fork)" bash -c "! grep -qE '^git -C .* (remote set-url|checkout)' '$LOG'"
check "no tap/update" bash -c "! grep -qE '^brew (tap|update)' '$LOG'"
before="$(snapshot)"
run_install
check "re-run: no change" test "$before" = "$(snapshot)"
check "re-run: nothing to change" has "Nothing to change"
finish

start "existing install, API mode (no core tap): taps the fork"
make_existing none
echo 'export EDITOR=vim' >"$H/.zprofile"
run_install
check "exit 0" test "$RC" -eq 0
check "tapped" logged "brew tap homebrew/core [API=1 REMOTE=$FORK_URL]"
check "origin fork" remote_is "$FORK_URL"
check "block in .zshenv" grep -qxF "$LINE_REMOTE" "$H/.zshenv"
check ".zprofile untouched" grep -qxF 'export EDITOR=vim' "$H/.zprofile"
check ".zprofile has no remote" bash -c "! grep -q HOMEBREW_ '$H/.zprofile'"
finish

start "existing install, core tap on upstream: switches to fork main"
make_existing "$UPSTREAM_URL"
run_install
check "exit 0" test "$RC" -eq 0
check "origin fork" remote_is "$FORK_URL"
check "HEAD = fork main" test "$("$REAL_GIT" -C "$(core_dir)" rev-parse HEAD)" = "$FORK_MAIN"
check "on branch main" test "$("$REAL_GIT" -C "$(core_dir)" symbolic-ref --short HEAD)" = main
check "plan warned about reset" has "local branch \"main\" is reset to origin/main"
check "brew update ran" logged "brew update"
before="$(snapshot)"; : >"$LOG"
run_install
check "re-run: no change" test "$before" = "$(snapshot)"
check "re-run: no git writes" bash -c "! grep -qE '(set-url|checkout|fetch)' '$LOG'"
finish

start "existing core tap with local changes: refuses, changes nothing"
make_existing "$UPSTREAM_URL"
echo dirty >>"$(core_dir)/Formula.rb"
before="$(snapshot)"
run_install
check "nonzero" test "$RC" -ne 0
check "says uncommitted" has "uncommitted changes"
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "existing shallow core tap: refuses before changing anything"
make_existing none
"$REAL_GIT" clone -q --depth 1 "file://$ROOT/upstream.git" "$(core_dir)"
"$REAL_GIT" -C "$(core_dir)" remote set-url origin "$UPSTREAM_URL"
before="$(snapshot)"
run_install
check "nonzero" test "$RC" -ne 0
check "says shallow" has "is a shallow clone"
check "gives the unshallow command" has "fetch --unshallow"
check "nothing changed" test "$before" = "$(snapshot)"
check "no profile written" test ! -e "$H/.zshenv"
check "no brew update" bash -c "! grep -q 'brew update' '$LOG'"
finish

start "bash with no profile: creates .bash_profile"
SH=/bin/bash run_install
check "exit 0" test "$RC" -eq 0
check ".bash_profile remote" grep -qxF "$LINE_REMOTE" "$H/.bash_profile"
check ".bash_profile api" grep -qxF "$LINE_API" "$H/.bash_profile"
check ".bash_profile brew" grep -qxF "$LINE_BREW" "$H/.bash_profile"
check ".bashrc brew" grep -qxF "$LINE_BREW" "$H/.bashrc"
check "non-login bash sees brew remote" test "$(env -i HOME="$H" bash -ic 'printf %s "$HOMEBREW_BREW_GIT_REMOTE"' 2>/dev/null </dev/null)" = "$BREW_FORK"
check "no .zprofile" test ! -e "$H/.zprofile"
before="$(snapshot)"
SH=/bin/bash run_install
check "re-run: no change" test "$before" = "$(snapshot)"
finish

start "bash with only .profile: edits .profile, doesn't create .bash_profile"
echo 'export FOO=1' >"$H/.profile"
SH=/bin/bash run_install
check "exit 0" test "$RC" -eq 0
check ".profile has remote" grep -qxF "$LINE_REMOTE" "$H/.profile"
check "no .bash_profile" test ! -e "$H/.bash_profile"
check ".bashrc also written (non-login bash)" grep -qxF "$LINE_REMOTE" "$H/.bashrc"
finish

start "bash with duplicate lines in .bash_profile and .bashrc"
printf '%s\n%s\n%s\n' "export HOMEBREW_CORE_GIT_REMOTE=$FORK_URL" "export HOMEBREW_CORE_GIT_REMOTE=$FORK_URL" "export HOMEBREW_NO_INSTALL_FROM_API=1" >"$H/.bash_profile"
printf '%s\n' "export HOMEBREW_CORE_GIT_REMOTE=https://example.invalid/x.git" >"$H/.bashrc"
SH=/bin/bash run_install
check "exit 0" test "$RC" -eq 0
check ".bash_profile remote lines all the fork" all_canonical HOMEBREW_CORE_GIT_REMOTE "$LINE_REMOTE" "$H/.bash_profile"
check ".bashrc fixed" grep -qxF "$LINE_REMOTE" "$H/.bashrc"
before="$(snapshot)"
SH=/bin/bash run_install
check "re-run: no change" test "$before" = "$(snapshot)"
finish

start "ZDOTDIR respected for zsh"
mkdir -p "$H/zdot"
run_install ZDOTDIR="$H/zdot"
check "exit 0" test "$RC" -eq 0
check "zdot/.zshenv written" grep -qxF "$LINE_REMOTE" "$H/zdot/.zshenv"
check "HOME/.zshenv written too (read first, before ZDOTDIR applies)" grep -qxF "$LINE_REMOTE" "$H/.zshenv"
finish

# The common way to set ZDOTDIR: in ~/.zshenv. A new terminal starts without it, reads
# ~/.zshenv, and then $ZDOTDIR/.zprofile and .zshrc -- never $ZDOTDIR/.zshenv.
start "ZDOTDIR set in ~/.zshenv: a new terminal sees the settings"
mkdir -p "$H/zdot"
printf '%s\n' 'export ZDOTDIR="$HOME/zdot"' >"$H/.zshenv"
run_install ZDOTDIR="$H/zdot"
check "exit 0" test "$RC" -eq 0
check "HOME/.zshenv has the settings" grep -qxF "$LINE_REMOTE" "$H/.zshenv"
check "HOME/.zshenv still sets ZDOTDIR" grep -qF 'export ZDOTDIR=' "$H/.zshenv"
check "fresh zsh (no ZDOTDIR preset) sees the remote" test "$(env -i HOME="$H" zsh -c 'printf %s "$HOMEBREW_CORE_GIT_REMOTE"')" = "$FORK_URL"
check "no false 'does not see' warning" bash -c '! grep -q "does not see all three" <<<"$1"' _ "$OUT"
before="$(snapshot)"
run_install ZDOTDIR="$H/zdot"
check "re-run: no change" test "$before" = "$(snapshot)"
finish

start "unknown shell: warns, edits no profile"
SH=/bin/tcsh run_install
check "exit 0" test "$RC" -eq 0
check "warns" has "Unrecognised login shell"
check "says brew will not use Intelbrew" has "will NOT use Intelbrew"
check "no profile files" test -z "$(ls -A "$H")"
finish

start "remote verification failure after tap: fails loudly, profile untouched"
run_install STUB_TAP_ORIGIN="$UPSTREAM_URL"
check "nonzero" test "$RC" -ne 0
check "says FAILED" has "Setup FAILED"
check "no profile written" test ! -e "$H/.zprofile"
check "no brew update" bash -c "! grep -q '^brew update' '$LOG'"
finish

start "remote verification failure after brew update"
run_install STUB_UPDATE_ORIGIN="https://github.com/someone/else"
check "nonzero" test "$RC" -ne 0
check "says FAILED" has "Setup FAILED"
finish

start "brew.env overriding the remote: refuses"
mkdir -p "$H/.homebrew"; echo "HOMEBREW_CORE_GIT_REMOTE=https://github.com/Homebrew/homebrew-core" >"$H/.homebrew/brew.env"
run_install
check "nonzero" test "$RC" -ne 0
check "names brew.env" has "brew.env sets HOMEBREW_CORE_GIT_REMOTE"
check "nothing installed" test ! -e "$P/bin/brew"
finish

# ---- real-world cases (TESTPLAN-realworld.md items 1-8) ---------------------------
STALE="https://github.com/fabiomanz/homebrew-core"
BREW_FORK="https://github.com/d4rkwyng/brew"
interactive() {  # interactive "<answers, one per line>" [env...]: run_install reading answers
  printf '%b' "$1" >"$T/answers"; shift
  run_install INTELBREW_YES=0 INTELBREW_TTY_IN="$T/answers" INTELBREW_TTY_OUT="$T/tty.out" "$@"
}
no_text() { ! grep -q -F -- "$1" <<<"$OUT"; }
line_of() { grep -n -F -- "$1" <<<"$OUT" | head -1 | cut -d: -f1; }
before_in_output() { local a b; a="$(line_of "$1")"; b="$(line_of "$2")"; [[ -n "$a" && -n "$b" && "$a" -lt "$b" ]]; }

start "item 1: settings only in .zprofile: also written to .zshenv for non-login zsh"
make_existing "$FORK_URL"
printf '%s\n' "$ALL3" >"$H/.zprofile"
cp "$H/.zprofile" "$T/zprofile.orig"
check "precondition: non-login zsh misses it" test -z "$(env -i HOME="$H" zsh -c 'printf %s "$HOMEBREW_CORE_GIT_REMOTE"')"
run_install
check "exit 0" test "$RC" -eq 0
check ".zshenv has remote" grep -qxF "$LINE_REMOTE" "$H/.zshenv"
check ".zshenv has api" grep -qxF "$LINE_API" "$H/.zshenv"
check ".zprofile unchanged" cmp -s "$T/zprofile.orig" "$H/.zprofile"
check "non-login zsh sees remote" test "$(env -i HOME="$H" zsh -c 'printf %s "$HOMEBREW_CORE_GIT_REMOTE"')" = "$FORK_URL"
check "installer checked non-login shell" has "a new nonlogin zsh shell sees all three settings"
before="$(snapshot)"
run_install
check "re-run: no change" test "$before" = "$(snapshot)"
finish

start "item 2: stale fabiomanz remote in .zprofile, .zshrc and .zshenv at once"
make_existing "$FORK_URL"
printf '%s\nexport HOMEBREW_CORE_GIT_REMOTE=%s\n' "$LINE_API" "$STALE" >"$H/.zprofile"
printf 'alias ll="ls -l"\nexport HOMEBREW_CORE_GIT_REMOTE="%s"\n' "$STALE" >"$H/.zshrc"
printf 'export HOMEBREW_CORE_GIT_REMOTE=%s.git\nexport PATH="/x:$PATH"\nexport HOMEBREW_CORE_GIT_REMOTE=%s\n' "$STALE" "$STALE" >"$H/.zshenv"
run_install HOMEBREW_CORE_GIT_REMOTE="$STALE"
check "exit 0" test "$RC" -eq 0
for f in .zprofile .zshrc .zshenv; do
  check "$f: every remote line is the fork" all_canonical HOMEBREW_CORE_GIT_REMOTE "$LINE_REMOTE" "$H/$f"
  check "$f: it is the fork" grep -qxF "$LINE_REMOTE" "$H/$f"
  check "$f: backed up" bash -c "ls '$H'/$f.intelbrew-backup-* >/dev/null 2>&1"
done
check "no fabiomanz left outside backups" bash -c "! grep -l fabiomanz '$H'/.zprofile '$H'/.zshrc '$H'/.zshenv"
check ".zshenv api added once" test "$(count 'HOMEBREW_NO_INSTALL_FROM_API=' "$H/.zshenv")" = 1
check ".zshrc alias kept" grep -qxF 'alias ll="ls -l"' "$H/.zshrc"
check "interactive login zsh sees fork" test "$(env -i HOME="$H" zsh -lic 'printf %s "$HOMEBREW_CORE_GIT_REMOTE"' 2>/dev/null)" = "$FORK_URL"
before="$(snapshot)"
run_install
check "re-run: no change" test "$before" = "$(snapshot)"
check "re-run: nothing to change" has "Nothing to change"
finish

start "item 3: env already right but core origin still upstream: switches, not 'already set up'"
make_existing "$UPSTREAM_URL"
printf '%s\n' "$ALL3" >"$H/.zshenv"
run_install "${CUR_ENV[@]}"
check "exit 0" test "$RC" -eq 0
check "not 'already set up'" no_text "Nothing to change"
check "plan names old origin" has "(was $UPSTREAM_URL)"
check "origin set explicitly" logged "git -C $(core_dir) config remote.origin.url $FORK_URL"
check "fetched" logged "git -C $(core_dir) fetch --force $FORK_URL +refs/heads/*:refs/remotes/origin/*"
check "reset to main" logged "git -C $(core_dir) checkout --force -B main origin/main"
check "origin fork" remote_is "$FORK_URL"
check "HEAD = fork main" test "$("$REAL_GIT" -C "$(core_dir)" rev-parse HEAD)" = "$FORK_MAIN"
check "verified" has "Verified: homebrew/core origin is $FORK_URL"
check "profile untouched" no_backups
before="$(snapshot)"; : >"$LOG"
run_install "${CUR_ENV[@]}"
check "re-run: no change" test "$before" = "$(snapshot)"
check "re-run: nothing to change" has "Nothing to change"
check "re-run: no box (this shell is current)" no_text "ACTION NEEDED"
finish

start "item 3: same state with uncommitted changes in core: refuses"
make_existing "$UPSTREAM_URL"
printf '%s\n' "$ALL3" >"$H/.zshenv"
echo dirty >>"$(core_dir)/Formula.rb"
before="$(snapshot)"
run_install "${CUR_ENV[@]}"
check "nonzero" test "$RC" -ne 0
check "says uncommitted" has "uncommitted changes"
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "item 4: started from a shell with a stale HOMEBREW_CORE_GIT_REMOTE: loud box"
run_install HOMEBREW_CORE_GIT_REMOTE="$STALE"
check "exit 0" test "$RC" -eq 0
check "box" has "| ACTION NEEDED"
check "names this terminal's stale value" has "This terminal has a DIFFERENT HOMEBREW_CORE_GIT_REMOTE:"
check "shows the stale value" has "$STALE"
check "exec \$SHELL -l" has "exec /bin/zsh -l"
check "new window" has "open a new window"
check "brew config check" has "brew config | grep -E 'GIT_REMOTE|NO_INSTALL_FROM_API'"
check "expected remote" has "HOMEBREW_CORE_GIT_REMOTE: $FORK_URL"
check "expected brew remote" has "HOMEBREW_BREW_GIT_REMOTE: $BREW_FORK"
check "names missing brew remote" has "This terminal does not have HOMEBREW_BREW_GIT_REMOTE set."
check "expected api" has "HOMEBREW_NO_INSTALL_FROM_API: set"
check "box is the last thing printed" test "$(tail -1 <<<"$OUT" | cut -c1-3)" = "+=="
run_install HOMEBREW_CORE_GIT_REMOTE="$STALE"
check "re-run from the same stale shell: still says so" has "This terminal has a DIFFERENT HOMEBREW_CORE_GIT_REMOTE:"
check "re-run: nothing to change" has "Nothing to change"
run_install "${CUR_ENV[@]}"
check "re-run from a new shell: no box" no_text "ACTION NEEDED"
finish

INFO="$ROOT/installed.json"
cat >"$INFO" <<'J'
{"formulae":[
 {"name":"openssl@4","tap":"homebrew/core","versions":{"stable":"4.0.0","head":null,"bottle":true},"revision":0,"installed":[{"version":"4.1.0"}],"bottle":{"stable":{"files":{"sonoma":{}}}}},
 {"name":"python@3.14","tap":"homebrew/core","versions":{"stable":"3.14.0","head":null,"bottle":true},"revision":0,"installed":[{"version":"3.14.0"},{"version":"3.14.10"}],"bottle":{"stable":{"files":{"arm64_sonoma":{},"sonoma":{}}}}},
 {"name":"samever","tap":"homebrew/core","versions":{"stable":"2.0","head":null,"bottle":true},"revision":2,"installed":[{"version":"2.0_1"}],"bottle":{"stable":{"files":{"sonoma":{}}}}},
 {"name":"lettersuffix","tap":"homebrew/core","versions":{"stable":"1.1.1w","head":null,"bottle":true},"revision":0,"installed":[{"version":"1.1.1"}],"bottle":{"stable":{"files":{"all":{}}}}},
 {"name":"rcinstalled","tap":"homebrew/core","versions":{"stable":"2.0","head":null,"bottle":true},"revision":0,"installed":[{"version":"2.0rc1"}],"bottle":{"stable":{"files":{"ventura":{}}}}},
 {"name":"armonly","tap":"homebrew/core","versions":{"stable":"1.0","head":null,"bottle":true},"revision":0,"installed":[{"version":"1.0"}],"bottle":{"stable":{"files":{"arm64_sonoma":{},"arm64_sequoia":{}}}}},
 {"name":"nobottle","tap":"homebrew/core","versions":{"stable":"1.0","head":null,"bottle":false},"revision":0,"installed":[{"version":"1.0"}],"bottle":{}},
 {"name":"sequoiaonly","tap":"homebrew/core","versions":{"stable":"1.0","head":null,"bottle":true},"revision":0,"installed":[{"version":"1.0"}],"bottle":{"stable":{"files":{"sequoia":{}}}}},
 {"name":"thirdparty","tap":"someone/tools","versions":{"stable":"1.0","head":null,"bottle":false},"revision":0,"installed":[{"version":"9.0"}],"bottle":{}},
 {"name":"headonly","tap":"homebrew/core","versions":{"stable":"1.0","head":"HEAD","bottle":true},"revision":0,"installed":[{"version":"HEAD-abc1234"}],"bottle":{"stable":{"files":{"sonoma":{}}}}}
],"casks":[]}
J

start "expat: installed on Sequoia, after brew update, and in the plan"
run_install STUB_MACOS=15.3
check "exit 0" test "$RC" -eq 0
check "in the plan" has "  brew install expat (a small library"
check "installed once, git mode, Intelbrew core" test "$(count "^brew install expat \[API=1 REMOTE=$FORK_URL\]" "$LOG")" = 1
check "after brew update" test "$(grep -n '^brew update' "$LOG" | head -1 | cut -d: -f1)" -lt "$(grep -n '^brew install expat' "$LOG" | cut -d: -f1)"
finish

start "expat: installed on Tahoe; a failure is only a warning"
run_install STUB_MACOS=26.1 STUB_EXPAT=fail
check "exit 0" test "$RC" -eq 0
check "tried" logged "brew install expat"
check "warned" has "Could not install expat."
check "still finishes" has "Intelbrew is set up."
finish

start "expat: not touched on Sonoma"
run_install STUB_MACOS=14.8
check "exit 0" test "$RC" -eq 0
check "not installed" not_logged "install expat"
check "not mentioned" not_has "expat"
finish

start "expat: left alone when it is already there"
make_existing "$UPSTREAM_URL"; mkdir -p "$P/opt/expat"
run_install STUB_MACOS=15.3
check "exit 0" test "$RC" -eq 0
check "not installed again" not_logged "install expat"
finish

start "expat: a set-up Mac gets the hint, nothing is installed"
make_existing "$FORK_URL"; "$REAL_GIT" -C "$(core_dir)" fetch -q origin; "$REAL_GIT" -C "$(core_dir)" checkout -q --force -B main origin/main
printf '%s\n' "$ALL3" >"$H/.zshenv"
run_install "${CUR_ENV[@]}" STUB_MACOS=15.3
check "exit 0" test "$RC" -eq 0
check "nothing to change" has "Nothing to change"
check "hint" has "run: brew install expat"
check "not installed" not_logged "install expat"
finish

start "expat: not needed once the fork's release is newer than 7.0.22"
"$REAL_GIT" -C "$ROOT/brewfork.git" tag 7.0.23 refs/tags/7.0.11
run_install STUB_MACOS=15.3
"$REAL_GIT" -C "$ROOT/brewfork.git" tag -d 7.0.23 >/dev/null
check "exit 0" test "$RC" -eq 0
check "not installed" not_logged "install expat"
finish

start "items 5+6: newer kegs and missing bottles listed after the switch (Sequoia)"
make_existing "$UPSTREAM_URL"
run_install STUB_INFO_JSON="$INFO" STUB_MACOS=15.3
check "exit 0" test "$RC" -eq 0
check "newer count" has "2 installed formula(e) are NEWER than Intelbrew's version"
check "openssl@4 listed" has "openssl@4 4.1.0 (Intelbrew has 4.0.0)"
check "python@3.14 newest keg listed" has "python@3.14 3.14.10 (Intelbrew has 3.14.0)"
check "won't downgrade note" has "These stay as they are (brew won't downgrade) until Intelbrew catches up;"
check "reinstall note" has "a reinstall would use the older fork version."
check "revision older: not listed" no_text "samever 2.0_1"
check "letter suffix older: not listed" no_text "lettersuffix 1.1.1 "
check "rc older: not listed" no_text "rcinstalled 2.0rc1"
check "other tap: ignored" no_text "thirdparty"
check "HEAD keg: not listed as newer" no_text "headonly HEAD"
check "no-bottle count" has "2 installed formula(e) have no Intelbrew bottle for macOS 15 on Intel; these will build from source"
check "no-bottle names" has "    armonly nobottle"
check "after the switch" before_in_output "Verified: homebrew/core origin" "NEWER than Intelbrew"
check "before the final message" before_in_output "will build from source on" "Intelbrew is set up"
before="$(snapshot)"
run_install STUB_INFO_JSON="$INFO" STUB_MACOS=15.3
check "re-run: no change" test "$before" = "$(snapshot)"
check "re-run: still lists them" has "openssl@4 4.1.0 (Intelbrew has 4.0.0)"
finish

start "item 6: on Sonoma a sequoia-only bottle doesn't count (no newer-OS fallback)"
make_existing "$FORK_URL"
run_install STUB_INFO_JSON="$INFO" STUB_MACOS=14.6
check "exit 0" test "$RC" -eq 0
check "3 without bottle" has "3 installed formula(e) have no Intelbrew bottle for macOS 14 on Intel"
check "names" has "    armonly nobottle sequoiaonly"
finish

start "item 6: long list is wrapped"
make_existing "$FORK_URL"
python3 -c '
import json; print(json.dumps({"formulae":[{"name":"formula-number-%02d" % i,"tap":"homebrew/core","versions":{"stable":"1"},"revision":0,"installed":[{"version":"1"}],"bottle":{}} for i in range(30)],"casks":[]}))' >"$T/many.json"
run_install STUB_INFO_JSON="$T/many.json"
check "count" has "30 installed formula(e) have no Intelbrew bottle"
check "wrapped to <= 76 columns" bash -c "! grep -E '^    formula-number' <<<\"\$0\" | awk 'length > 76 {bad=1} END {exit !bad}'" "$OUT"
check "several lines" test "$(grep -c '^    formula-number' <<<"$OUT")" -ge 5
finish

start "item 7: one-time size/time notice before the core clone"
run_install
check "exit 0" test "$RC" -eq 0
check "notice" has "One-time download: homebrew/core from the fork is about 1.5 GB; expect roughly 5-15 minutes"
check "notice before tap command" bash -c "a=\$(grep -n 'One-time download' <<<\"\$0\" | cut -d: -f1); b=\$(grep -n '^+ .*brew tap homebrew/core' <<<\"\$0\" | cut -d: -f1); [[ \$a -lt \$b ]]" "$OUT"
finish

start "item 7: no clone notice when switching an existing core tap"
make_existing "$UPSTREAM_URL"
run_install
check "exit 0" test "$RC" -eq 0
check "no notice" no_text "One-time download"
finish

# ---- item 8: Homebrew/brew from the Intelbrew brew fork (d4rkwyng/brew) -------------
start "item 8: brew on upstream: switched to the fork's release tag as a planned change"
make_existing "$FORK_URL" upstream
printf '%s\n%s\nexport HOMEBREW_BREW_GIT_REMOTE=%s\n' "$LINE_API" "$LINE_REMOTE" "$BREW_UP_URL" >"$H/.zshenv"
printf 'export EDITOR=vim\nexport HOMEBREW_BREW_GIT_REMOTE="https://github.com/someone/brew.git"\n' >"$H/.zprofile"
check "precondition: local upstream tag 7.0.11" test "$(brew_head)" = "$BREW_UP_TAG"
run_install HOMEBREW_BREW_GIT_REMOTE="$BREW_UP_URL" HOMEBREW_CORE_GIT_REMOTE="$FORK_URL" HOMEBREW_NO_INSTALL_FROM_API=1
check "exit 0" test "$RC" -eq 0
check "plan: origin change" has "set origin to $BREW_FORK (was upstream $BREW_UP_URL)"
check "plan: tag checkout" has "fetch its tags and check out release tag 7.0.11"
check "no reset-to-upstream offer" no_text "Reset Homebrew/brew"
check "no fork warning" no_text "come from a fork"
check "set origin" logged "git -C $P/Homebrew config remote.origin.url $BREW_FORK"
check "fetched tags with --force" logged "git -C $P/Homebrew fetch --force --tags origin"
check "checked out like brew update" logged "git -C $P/Homebrew checkout --force -B stable refs/tags/7.0.11"
check "brew at the fork's 7.0.11 (local upstream tag replaced)" brew_at_fork_tag
check "verified" has "Verified: Homebrew/brew origin is $BREW_FORK, at release 7.0.11"
check "brew update ran with the fork" grep -qx "brewenv BREW_GIT_REMOTE=$BREW_FORK" "$LOG"
check ".zshenv upstream value rewritten" test "$(count 'HOMEBREW_BREW_GIT_REMOTE=' "$H/.zshenv")" = 1
check ".zshenv brew line canonical" grep -qxF "$LINE_BREW" "$H/.zshenv"
check ".zprofile other fork rewritten" grep -qxF "$LINE_BREW" "$H/.zprofile"
check ".zprofile rest kept" grep -qxF 'export EDITOR=vim' "$H/.zprofile"
check "no other fork left" bash -c "! grep -q someone '$H/.zprofile' '$H/.zshenv'"
check "backups made" bash -c "ls '$H'/.zprofile.intelbrew-backup-* '$H'/.zshenv.intelbrew-backup-* >/dev/null"
check "core untouched" remote_is "$FORK_URL"
check "box: this terminal has upstream" has "This terminal has a DIFFERENT HOMEBREW_BREW_GIT_REMOTE:"
before="$(snapshot)"; : >"$LOG"
run_install "${CUR_ENV[@]}"
check "re-run: exit 0" test "$RC" -eq 0
check "re-run: nothing to change" has "Nothing to change"
check "re-run: no change" test "$before" = "$(snapshot)"
check "re-run: no git writes" bash -c "! grep -qE '(config remote|checkout|fetch|tag -d)' '$LOG'"
check "re-run: no box" no_text "ACTION NEEDED"
finish

start "item 8: brew on a different, unknown fork: switched (no offer, no reset)"
make_existing "$FORK_URL" "https://github.com/someone/brew"
printf '%s\n' "$ALL3" >"$H/.zshenv"
interactive 'S\nn\nyes\n' "${CUR_ENV[@]}"   # S, casks: n, Proceed: yes
check "exit 0" test "$RC" -eq 0
check "plan names the other fork" has "set origin to $BREW_FORK (was a different Homebrew/brew fork: https://github.com/someone/brew)"
check "only the Proceed question" test "$(grep -o 'Type "yes"' "$T/tty.out" | wc -l | tr -d ' ')" = 1
check "the only Y/n question is the casks one" test "$(grep -o 'Y/n' "$T/tty.out" | wc -l | tr -d ' ')" = 1
check "and it is about casks" grep -qF 'Enable casks?' "$T/tty.out"
check "brew on the fork tag" brew_at_fork_tag
check "profile untouched" no_backups
finish

start "item 8: declining the plan changes nothing"
make_existing "$FORK_URL" upstream
printf '%s\n' "$ALL3" >"$H/.zshenv"
before="$(snapshot)"
interactive 'S\nn\n\n' "${CUR_ENV[@]}"   # S, casks: n, Proceed: (empty)
check "nonzero" test "$RC" -ne 0
check "stopped" has "Stopped. Nothing was changed."
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "item 8: brew with no origin (bare checkout): gets the fork"
make_existing "$FORK_URL" bare
printf '%s\n' "$ALL3" >"$H/.zshenv"
run_install "${CUR_ENV[@]}"
check "exit 0" test "$RC" -eq 0
check "plan: none set" has "set origin to $BREW_FORK (none set)"
check "brew on the fork tag" brew_at_fork_tag
finish

start "item 8: fork origin but an old commit (old fork main) and a stale upstream tag"
make_existing "$FORK_URL"
"$REAL_GIT" -C "$P/Homebrew" checkout -q --force -B main "$BREW_FORK_MAIN"
"$REAL_GIT" -C "$P/Homebrew" tag 7.0.12 "$BREW_FORK_MAIN"   # e.g. fetched from upstream earlier
"$REAL_GIT" -C "$P/Homebrew" tag 6.9.0 "$BREW_FORK_MAIN"    # older ones are left alone
printf '%s\n' "$ALL3" >"$H/.zshenv"
run_install "${CUR_ENV[@]}"
check "exit 0" test "$RC" -eq 0
check "no origin change planned" no_text "set origin to"
check "plan: stale tag" has "brew update would otherwise pick): 7.0.12"
check "stale tag deleted" bash -c "! '$REAL_GIT' -C '$P/Homebrew' rev-parse -q --verify refs/tags/7.0.12"
check "older tag kept" "$REAL_GIT" -C "$P/Homebrew" rev-parse -q --verify refs/tags/6.9.0
check "brew on the fork tag" brew_at_fork_tag
before="$(snapshot)"
run_install "${CUR_ENV[@]}"
check "re-run: no change" test "$before" = "$(snapshot)"
check "re-run: nothing to change" has "Nothing to change"
finish

start "item 8: uncommitted changes in Homebrew/brew: refuses, changes nothing"
make_existing "$FORK_URL" upstream
printf '%s\n' "$ALL3" >"$H/.zshenv"
echo dirty >>"$P/Homebrew/VERSION"
before="$(snapshot)"
run_install "${CUR_ENV[@]}"
check "nonzero" test "$RC" -ne 0
check "says uncommitted" has "(Homebrew/brew) has uncommitted changes"
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "item 8: brew.env with another brew remote: refuses"
mkdir -p "$H/.homebrew"; echo "HOMEBREW_BREW_GIT_REMOTE=$BREW_UP_URL" >"$H/.homebrew/brew.env"
run_install
check "nonzero" test "$RC" -ne 0
check "names brew.env" has "brew.env sets HOMEBREW_BREW_GIT_REMOTE=$BREW_UP_URL"
check "nothing installed" test ! -e "$P/bin/brew"
finish

start "item 8: brew.env with the fork is fine"
mkdir -p "$H/.homebrew"; echo "  HOMEBREW_BREW_GIT_REMOTE=$BREW_FORK.git" >"$H/.homebrew/brew.env"
run_install
check "exit 0" test "$RC" -eq 0
check "brew on the fork tag" brew_at_fork_tag
finish

start "brew.env: quoted value refused (bin/brew exports it with the quotes)"
mkdir -p "$H/.homebrew"; echo "HOMEBREW_CORE_GIT_REMOTE=\"$FORK_URL\"" >"$H/.homebrew/brew.env"
run_install
check "nonzero" test "$RC" -ne 0
check "names brew.env" has "brew.env sets HOMEBREW_CORE_GIT_REMOTE"
finish

start "brew.env: indented other value refused (bin/brew strips the indent)"
mkdir -p "$H/.homebrew"; echo "   HOMEBREW_CORE_GIT_REMOTE=$UPSTREAM_URL" >"$H/.homebrew/brew.env"
run_install
check "nonzero" test "$RC" -ne 0
check "names brew.env" has "brew.env sets HOMEBREW_CORE_GIT_REMOTE"
finish

start "profile: duplicate in if/else kept, multi-assignment line left alone"
make_existing "$FORK_URL"
printf 'if false; then\n  export HOMEBREW_CORE_GIT_REMOTE=https://example.invalid/a\nelse\n  export HOMEBREW_CORE_GIT_REMOTE=https://example.invalid/b\nfi\nexport HOMEBREW_NO_INSTALL_FROM_API=1 HOMEBREW_NO_ANALYTICS=1\n' >"$H/.bash_profile"
SH=/bin/bash run_install
check "exit 0" test "$RC" -eq 0
check ".bash_profile still parses" /bin/bash -n "$H/.bash_profile"
check "else branch rewritten, not emptied" test "$(count "^  $(printf '%s' "$LINE_REMOTE" | sed 's/[.]/\\./g')\$" "$H/.bash_profile")" = 2
check "multi-assignment kept whole" grep -qxF 'export HOMEBREW_NO_INSTALL_FROM_API=1 HOMEBREW_NO_ANALYTICS=1' "$H/.bash_profile"
check "login bash sees all three" test "$(env -i HOME="$H" /bin/bash -lc 'printf %s "$HOMEBREW_CORE_GIT_REMOTE|$HOMEBREW_NO_INSTALL_FROM_API|$HOMEBREW_NO_ANALYTICS"' 2>/dev/null)" = "$FORK_URL|1|1"
before="$(snapshot)"
SH=/bin/bash run_install
check "re-run: no change" test "$before" = "$(snapshot)"
finish

start "item 8: other-fork spelling in .bashrc, stale value in .bash_profile: rewritten, idempotent"
printf 'export HOMEBREW_BREW_GIT_REMOTE=%s\nexport HOMEBREW_BREW_GIT_REMOTE=%s\n%s\n' "$BREW_UP_URL" "$BREW_FORK" "$LINE_API" >"$H/.bash_profile"
printf '  HOMEBREW_BREW_GIT_REMOTE=https://github.com/someone/brew\n' >"$H/.bashrc"
SH=/bin/bash run_install
check "exit 0" test "$RC" -eq 0
check ".bash_profile every brew line canonical" all_canonical HOMEBREW_BREW_GIT_REMOTE "$LINE_BREW" "$H/.bash_profile"
check ".bash_profile canonical" grep -qxF "$LINE_BREW" "$H/.bash_profile"
check ".bashrc rewritten in place (indent kept)" grep -qxF "  $LINE_BREW" "$H/.bashrc"
check ".bashrc brew once" test "$(count 'HOMEBREW_BREW_GIT_REMOTE=' "$H/.bashrc")" = 1
before="$(snapshot)"
SH=/bin/bash run_install
check "re-run: no change" test "$before" = "$(snapshot)"
finish

start "item 8: old intelbrew block without the brew line: the line goes inside it"
make_existing "$FORK_URL"
printf 'export A=1\n# >>> intelbrew >>>\n%s\n%s\n# <<< intelbrew <<<\nexport B=2\n' "$LINE_API" "$LINE_REMOTE" >"$H/.zshenv"
run_install "${CUR_ENV[@]}"
check "exit 0" test "$RC" -eq 0
check "still one block" test "$(count '^# >>> intelbrew >>>' "$H/.zshenv")" = 1
check "brew line inside the block" test "$(sed -n '/^# >>> intelbrew >>>$/,/^# <<< intelbrew <<<$/p' "$H/.zshenv" | grep -cxF "$LINE_BREW")" = 1
check "after the block untouched" test "$(tail -1 "$H/.zshenv")" = "export B=2"
before="$(snapshot)"
run_install "${CUR_ENV[@]}"
check "re-run: no change" test "$before" = "$(snapshot)"
finish

start "item 8: fork more than one release behind upstream: warns"
for t in 7.0.12 7.0.13; do "$REAL_GIT" -C "$ROOT/brewsrc" tag "$t" 7.0.11 && "$REAL_GIT" -C "$ROOT/brewsrc" push -q "$ROOT/brewup.git" "refs/tags/$t"; done
make_existing "$FORK_URL"
printf '%s\n' "$ALL3" >"$H/.zshenv"
run_install "${CUR_ENV[@]}"
check "exit 0" test "$RC" -eq 0
check "lag warning" has "newest release is 7.0.11, 2 releases behind upstream Homebrew 7.0.13"
check "still nothing to change" has "Nothing to change"
"$REAL_GIT" -C "$ROOT/brewup.git" tag -d 7.0.13 >/dev/null
run_install "${CUR_ENV[@]}"
check "one behind: no warning" no_text "releases behind upstream"
"$REAL_GIT" -C "$ROOT/brewup.git" tag -d 7.0.12 >/dev/null
for t in 7.0.12 7.0.13; do "$REAL_GIT" -C "$ROOT/brewsrc" tag -d "$t" >/dev/null; done
finish

start "item 8: fork unreachable on a fresh Mac: refuses before changing anything"
mv "$ROOT/brewfork.git" "$ROOT/brewfork.offline"
run_install
mv "$ROOT/brewfork.offline" "$ROOT/brewfork.git"
check "nonzero" test "$RC" -ne 0
check "says so" has "Could not read release tags from $BREW_FORK"
check "nothing installed" test ! -e "$P/bin/brew"
check "no profile" test ! -e "$H/.zshenv"
finish

start "item 8: brew update leaving brew off the tag (developer mode): warns"
make_existing "$UPSTREAM_URL"
run_install STUB_UPDATE_BREW_REF="$BREW_FORK_MAIN"
check "exit 0" test "$RC" -eq 0
check "warns" has "not the fork's release tag 7.0.11."
check "warning is accurate: developer mode follows the default branch" has 'developer mode (HOMEBREW_DEVELOPER) brew update follows the fork'"'"'s default branch `intelbrew`'
finish

start "item 9: no future-option comment, the fork is the brew remote"
check "old marker gone" bash -c "! grep -q 'FUTURE OPTION' '$INSTALL'"
check "fork is BREW_GIT_REMOTE" grep -qF 'BREW_GIT_REMOTE="https://github.com/d4rkwyng/brew"' "$INSTALL"
check "no reset offer" bash -c "! grep -q 'Reset Homebrew/brew' '$INSTALL'"
finish

# ---- existing Homebrew: the [S]witch / [U]ninstall / [Q]uit prompt ------------------
no_tmp_left() { [[ -z "$(find "$T" -maxdepth 1 -name 'intelbrew.*' -print -quit)" ]]; }  # the installer's $tmpdir

start "prompt: empty answer means [S]witch"
make_existing "$FORK_URL" upstream
interactive '\nn\nyes\n'   # [S] by default, casks: n, Proceed: yes
check "exit 0" test "$RC" -eq 0
check "prompt shown" grep -qF '[S] Switch it to Intelbrew in place (default).' "$T/tty.out"
check "switched, not uninstalled" brew_at_fork_tag
check "no uninstaller download" bash -c "! grep -q '^curl' '$LOG'"
finish

start "prompt: [Q] quits and changes nothing"
make_existing "$FORK_URL" upstream
before="$(snapshot)"
interactive 'q\n'
check "nonzero" test "$RC" -ne 0
check "says quit" has "Quit. Nothing was changed."
check "nothing changed" test "$before" = "$(snapshot)"
check "no uninstaller download" bash -c "! grep -q '^curl' '$LOG'"
finish

start "prompt: [U] without typing yes changes nothing"
make_existing "$FORK_URL" upstream
before="$(snapshot)"
interactive 'U\ny\n'
check "nonzero" test "$RC" -ne 0
check "says not confirmed" has "Not confirmed. Nothing was changed."
check "nothing changed" test "$before" = "$(snapshot)"
check "no uninstaller download" bash -c "! grep -q '^curl' '$LOG'"
finish

start "prompt: [U] when the uninstaller can't be downloaded: refuses, changes nothing"
make_existing "$FORK_URL" upstream
before="$(snapshot)"
interactive 'U\nyes\n' STUB_CURL=fail
check "nonzero" test "$RC" -ne 0
check "says so" has "Could not download Homebrew's uninstaller"
check "uninstaller not run" bash -c "! grep -q '^uninstaller' '$LOG'"
check "nothing changed" test "$before" = "$(snapshot)"
check "no temp files left" no_tmp_left
finish

start "prompt: [U] declined at the uninstaller's own prompt: stops, changes nothing"
make_existing "$FORK_URL" upstream
before="$(snapshot)"
interactive 'U\nyes\nn\n'
check "nonzero" test "$RC" -ne 0
check "uninstaller ran with the prefix" logged "uninstaller --path $P"
check "says it stopped" has "Homebrew's uninstaller stopped (declined at its prompt"
check "nothing changed" test "$before" = "$(snapshot)"
check "no temp files left" no_tmp_left
finish

start "prompt: [U] then a fresh install from the fork"
make_existing "$UPSTREAM_URL" upstream
interactive 'U\nyes\ny\nn\nyes\n'   # U, confirm, uninstaller's y, casks: n, Proceed
check "exit 0" test "$RC" -eq 0
check "uninstaller ran with the prefix" logged "uninstaller --path $P"
check "then planned as fresh" has "Homebrew: fresh install at $P."
check "brew cloned from the fork" logged "git clone --origin origin --config core.autocrlf=false $BREW_FORK $P/Homebrew"
check "brew at the fork's release tag" brew_at_fork_tag
check "core tapped from the fork" remote_is "$FORK_URL"
check "no sudo" bash -c "! grep -q '^sudo' '$LOG'"
check "no temp files left" no_tmp_left
finish

# Platform checks
platform_case() {  # platform_case "<name>" accept|refuse "<expected text or ->" env...
  local name="$1" want="$2" text="$3"; shift 3
  start "$name"
  run_install "$@"
  if [[ "$want" == accept ]]; then
    check "accepted" test "$RC" -eq 0
    check "installed" test -L "$P/bin/brew"
  else
    check "refused" test "$RC" -ne 0
    check "nothing installed" test ! -e "$P/bin/brew"
    check "no profile (HOME untouched)" test -z "$(find "$H" -mindepth 1 -print -quit)"
  fi
  [[ "$text" == - ]] || check "says: $text" has "$text"
  finish
}
platform_case "Sequoia 15.3 accepted"            accept - STUB_MACOS=15.3
platform_case "Sonoma 14.0 accepted"             accept - STUB_MACOS=14.0
platform_case "Tahoe 26.1 accepted"              accept - STUB_MACOS=26.1
platform_case "MacPro6,1 (OCLP, Sequoia) accepted" accept - STUB_MODEL=MacPro6,1 STUB_MACOS=15.7
platform_case "Ventura 13.6 refused"             refuse "older than macOS 14" STUB_MACOS=13.6.7
platform_case "Big Sur 11 refused"               refuse "older than macOS 14" STUB_MACOS=11.7.10
platform_case "Apple Silicon refused"            refuse "Apple Silicon" STUB_ARCH=arm64
platform_case "Rosetta refused"                  refuse "Apple Silicon" STUB_TRANSLATED=1
platform_case "Penryn CPU refused"               refuse "lacks: SSE4.2 POPCNT AES PCLMULQDQ" "STUB_FEATURES=FPU SSE3 SSSE3 SSE4.1"
platform_case "Nehalem CPU refused"              refuse "lacks: AES PCLMULQDQ" "STUB_FEATURES=FPU SSE3 SSSE3 SSE4.1 SSE4.2 POPCNT"
platform_case "Core i3 without AES-NI refused"   refuse "lacks: AES." "STUB_FEATURES=FPU SSE3 PCLMULQDQ SSSE3 SSE4.1 SSE4.2 POPCNT"
platform_case "no CLT refused"                refuse "Command Line Tools are not installed" STUB_CLT=no STUB_PKGUTIL=no
platform_case "CLT via pkgutil fallback accepted" accept - STUB_CLT=no STUB_PKGUTIL=yes

# A brew symlink left pointing nowhere (Homebrew/ deleted by hand) must be caught before
# anything changes, not by `ln -s` failing after the sudo mkdir and the clone.
start "dangling bin/brew symlink: refuses before changing anything"
mkdir -p "$P/bin"; ln -s ../Homebrew/bin/brew "$P/bin/brew"
run_install
check "nonzero" test "$RC" -ne 0
check "names the broken symlink" has "broken symlink"
check "no clone" test ! -e "$P/Homebrew"
check "no profile (HOME untouched)" test -z "$(find "$H" -mindepth 1 -print -quit)"
finish

# An empty Homebrew/ directory with no brew is what an interrupted or failed clone
# leaves behind; a re-run must install normally, not refuse as a "partial Homebrew".
start "empty Homebrew/ left by a failed clone: re-run installs"
mkdir -p "$P/Homebrew"
run_install INTELBREW_YES=1
check "zero" test "$RC" -eq 0
check "not refused as partial" not_has "partial Homebrew"
check "installed" test -L "$P/bin/brew"
finish

# A Homebrew/ with content but no brew is still refused.
start "non-empty Homebrew/ without bin/brew: still refuses as partial"
mkdir -p "$P/Homebrew"; : >"$P/Homebrew/something"
run_install INTELBREW_YES=1
check "nonzero" test "$RC" -ne 0
check "says partial" has "partial Homebrew"
check "no profile (HOME untouched)" test -z "$(find "$H" -mindepth 1 -print -quit)"
finish

# A brew elsewhere on PATH (e.g. /opt/homebrew on an Intel Mac) with none in the prefix:
# refused before anything changes, and the message says what to do.
start "brew outside the prefix on PATH: refuses, says how to proceed"
mkdir -p "$T/elsewhere/bin"; cp "$STUBS/brew-impl" "$T/elsewhere/bin/brew"
run_install PATH="$T/elsewhere/bin:$STUBS:/usr/bin:/bin:/usr/sbin:/sbin"
check "nonzero" test "$RC" -ne 0
check "names it" has "Found brew at $T/elsewhere/bin/brew, outside $P."
check "says what to do" has "Take it off your PATH (or uninstall it), then run this again. Nothing was changed."
check "no clone" test ! -e "$P/Homebrew"
check "nothing in the prefix" test -z "$(find "$P" -mindepth 1 -print -quit)"
check "no profile (HOME untouched)" test -z "$(find "$H" -mindepth 1 -print -quit)"
finish

# ---- optional: homebrew/cask (asked whenever it is off, default Yes) ---------------
cask_tap_dir() { echo "$P/Homebrew/Library/Taps/homebrew/homebrew-cask"; }
CASK_Q='Enable casks? One-time download, about 620 MB. [Y/n]: '
CASK_BOX='| Casks are OFF: apps installed with brew install --cask'
CASK_HINT='Casks (brew install --cask) are not enabled; to add them, run this again with --casks (about 620 MB).'
CASK_YES_NO='Enable casks? (no: --yes only makes the required changes)'
CASK_PLAN='  brew tap homebrew/cask: full clone of Homebrew/homebrew-cask (about 620 MB), for brew install --cask'
CASK_OFF='  casks: not enabled (brew install --cask needs them; run this again with --casks to add them)'
cask_tapped_ok() { logged "brew tap homebrew/cask [API=1 REMOTE=$FORK_URL]" && test -d "$(cask_tap_dir)/.git"; }
no_cask_tap() { ! logged "brew tap homebrew/cask" && test ! -e "$(cask_tap_dir)"; }

start "casks: fresh, interactive, Enter (empty answer) means Yes"
interactive '\nyes\n'
check "exit 0" test "$RC" -eq 0
check "boxed note on the terminal" grep -qF "$CASK_BOX" "$T/tty.out"
check "question asked on the terminal" grep -qF "$CASK_Q" "$T/tty.out"
check "asked before Proceed" bash -c 'a=$(grep -o "Y/n\|Type \"yes\"" "$1" | head -1); [[ "$a" == Y/n ]]' _ "$T/tty.out"
check "plan shows the tap" has "$CASK_PLAN"
check "tapped" cask_tapped_ok
check "core still set up" remote_is "$FORK_URL"
finish

start "casks: fresh, interactive, answer n: no tap, hint"
interactive 'n\nyes\n'
check "exit 0" test "$RC" -eq 0
check "plan says not enabled" has "$CASK_OFF"
check "hint" has "$CASK_HINT"
check "no cask tap" no_cask_tap
check "core still set up" remote_is "$FORK_URL"
finish

start "casks: fresh, interactive, unclear answer is asked again"
interactive 'maybe\nN\nyes\n'
check "exit 0" test "$RC" -eq 0
check "asked twice" test "$(grep -o 'Y/n' "$T/tty.out" | wc -l | tr -d ' ')" = 2
check "says how to answer" grep -qF 'Please answer y or n.' "$T/tty.out"
check "no cask tap" no_cask_tap
finish

start "casks: fresh, --no-casks: not asked, not tapped"
INSTALL_ARGS=(--no-casks)
interactive 'yes\n'
check "exit 0" test "$RC" -eq 0
check "not asked" bash -c '! grep -q "Y/n" "$1"' _ "$T/tty.out"
check "plan says not enabled" has "$CASK_OFF"
check "no cask tap" no_cask_tap
finish

start "casks: interactive, answer y taps homebrew/cask"
interactive 'y\nyes\n'
check "exit 0" test "$RC" -eq 0
check "plan shows the tap" has "$CASK_PLAN"
check "tap line is in the plan, before anything runs" before_in_output "$CASK_PLAN" "+ git clone"
check "tapped" cask_tapped_ok
check "after the core tap" bash -c 'a=$(grep -n "^brew tap homebrew/core" "$1" | cut -d: -f1); b=$(grep -n "^brew tap homebrew/cask" "$1" | cut -d: -f1); [[ -n $a && -n $b && $a -lt $b ]]' _ "$LOG"
check "size notice" has "One-time download: homebrew/cask is about 620 MB."
check "says enabled" has "Casks enabled: homebrew/cask is tapped"
finish

start "casks: interactive, y then declining Proceed changes nothing"
make_existing "$FORK_URL" upstream
printf '%s\n' "$ALL3" >"$H/.zshenv"
before="$(snapshot)"
interactive 'S\ny\nno\n' "${CUR_ENV[@]}"
check "nonzero" test "$RC" -ne 0
check "plan showed the tap" has "$CASK_PLAN"
check "nothing changed" test "$before" = "$(snapshot)"
check "no cask tap" no_cask_tap
finish

start "casks: --yes alone does not tap and says why"
run_install
check "exit 0" test "$RC" -eq 0
check "says no because of --yes" has "$CASK_YES_NO"
check "hint" has "$CASK_HINT"
check "plan says not enabled" has "$CASK_OFF"
check "no cask tap" no_cask_tap
finish

start "casks: --casks with --yes taps without asking"
INSTALL_ARGS=(--casks)
run_install
check "exit 0" test "$RC" -eq 0
check "not asked" no_text "Enable casks?"
check "plan shows the tap" has "$CASK_PLAN"
check "tapped" cask_tapped_ok
check "core tapped too" remote_is "$FORK_URL"
before="$(snapshot)"; : >"$LOG"
run_install
check "re-run: nothing to change" has "Nothing to change"
check "re-run: no casks hint (already tapped)" no_text "Casks (brew install --cask) are not enabled"
check "re-run: no change" test "$before" = "$(snapshot)"
finish

start "casks: INTELBREW_CASKS=1, interactive: taps without asking"
interactive 'yes\n' INTELBREW_CASKS=1
check "exit 0" test "$RC" -eq 0
check "not asked" bash -c '! grep -q "Y/n" "$1"' _ "$T/tty.out"
check "tapped" cask_tapped_ok
finish

start "casks: already tapped: no question, plan says so"
make_existing "$UPSTREAM_URL"
"$REAL_GIT" init -q "$(cask_tap_dir)"
interactive 'S\nyes\n'
check "exit 0" test "$RC" -eq 0
check "not asked" bash -c '! grep -q "Y/n" "$1"' _ "$T/tty.out"
check "plan says already tapped" has "  casks: homebrew/cask is already tapped (not changed)"
check "no cask tap" bash -c '! grep -q "brew tap homebrew/cask" "$1"' _ "$LOG"
finish

start "casks: already set up otherwise: --casks taps it; without it, a hint and no change"
make_existing "$FORK_URL"
printf '%s\n' "$ALL3" >"$H/.zshenv"
before="$(snapshot)"
run_install "${CUR_ENV[@]}"
check "exit 0" test "$RC" -eq 0
check "nothing to change" has "Nothing to change"
check "hint" has "$CASK_HINT"
check "says no because of --yes" has "$CASK_YES_NO"
check "no change" test "$before" = "$(snapshot)"
INSTALL_ARGS=(--casks)
run_install "${CUR_ENV[@]}"
check "--casks: exit 0" test "$RC" -eq 0
check "--casks: not 'Nothing to change'" no_text "Nothing to change"
check "--casks: plan shows the tap" has "$CASK_PLAN"
check "--casks: tapped" cask_tapped_ok
check "--casks: no brew update needed for it" bash -c '! grep -q "^brew update" "$1"' _ "$LOG"
check "--casks: profile untouched" no_backups
finish

# The re-run case: Intelbrew already set up, casks off, run again from a terminal.
setup_done_no_casks() {
  make_existing "$FORK_URL"
  printf '%s\n' "$ALL3" >"$H/.zshenv"
}
start "casks: already set up, interactive y: taps casks only, exits cleanly"
setup_done_no_casks
interactive 'S\ny\n' "${CUR_ENV[@]}"   # S, casks: y
check "exit 0" test "$RC" -eq 0
check "still says already set up" has "Already set up"
check "boxed note on the terminal" grep -qF "$CASK_BOX" "$T/tty.out"
check "asked" grep -qF "$CASK_Q" "$T/tty.out"
check "no Proceed question" bash -c '! grep -q "Type \"yes\"" "$1"' _ "$T/tty.out"
check "tapped" cask_tapped_ok
check "says enabled" has "Casks enabled: homebrew/cask is tapped"
check "no hint" no_text "$CASK_HINT"
check "nothing else ran" bash -c '! grep -qE "^brew update|config remote|checkout|^git clone" "$1"' _ "$LOG"
check "profile untouched" no_backups
check "core untouched" remote_is "$FORK_URL"
finish

start "casks: already set up, interactive Enter (default): taps"
setup_done_no_casks
interactive '\n\n' "${CUR_ENV[@]}"   # [S] by default, casks: Enter
check "exit 0" test "$RC" -eq 0
check "tapped" cask_tapped_ok
check "profile untouched" no_backups
finish

start "casks: already set up, interactive n: no tap, hint, nothing changed"
setup_done_no_casks
before="$(snapshot)"
interactive 'S\nn\n' "${CUR_ENV[@]}"   # S, casks: n
check "exit 0" test "$RC" -eq 0
check "asked" grep -qF "$CASK_Q" "$T/tty.out"
check "hint" has "$CASK_HINT"
check "no cask tap" no_cask_tap
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "casks: already set up, --no-casks / INTELBREW_CASKS=0: not asked, no tap"
setup_done_no_casks
before="$(snapshot)"
INSTALL_ARGS=(--no-casks)
interactive 'S\ny\n' "${CUR_ENV[@]}"
check "--no-casks: exit 0" test "$RC" -eq 0
check "--no-casks: not asked" bash -c '! grep -q "Y/n" "$1"' _ "$T/tty.out"
check "--no-casks: says so" has "Casks (brew install --cask) are not enabled (--no-casks given)."
check "--no-casks: no cask tap" no_cask_tap
INSTALL_ARGS=()
interactive 'S\ny\n' INTELBREW_CASKS=0 "${CUR_ENV[@]}"
check "CASKS=0: exit 0" test "$RC" -eq 0
check "CASKS=0: not asked" bash -c '! grep -q "Y/n" "$1"' _ "$T/tty.out"
check "CASKS=0: no cask tap" no_cask_tap
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "casks: already set up, input closed (no answer): no tap, hint, no hang"
setup_done_no_casks
before="$(snapshot)"
interactive '' "${CUR_ENV[@]}"   # input ends at once: [S] by default, then no cask answer
check "exit 0" test "$RC" -eq 0
check "asked" grep -qF "$CASK_Q" "$T/tty.out"
check "says no answer" has "No answer (input closed): casks not enabled."
check "hint" has "$CASK_HINT"
check "no cask tap" no_cask_tap
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "casks: already set up, --casks --yes: taps"
setup_done_no_casks
INSTALL_ARGS=(--casks --yes)
run_install INTELBREW_YES=0 "${CUR_ENV[@]}"
check "exit 0" test "$RC" -eq 0
check "not asked" no_text "Enable casks?"
check "tapped" cask_tapped_ok
check "profile untouched" no_backups
finish

start "casks: tap failure warns, core setup still completes"
INSTALL_ARGS=(--casks)
run_install STUB_CASK_TAP=fail
check "exit 0" test "$RC" -eq 0
check "warns" has "brew tap homebrew/cask failed"
check "core set up" remote_is "$FORK_URL"
check "profile written" grep -qxF "$LINE_REMOTE" "$H/.zshenv"
check "brew update ran" logged "brew update"
finish

start "unknown option still refused"
INSTALL_ARGS=(--cask)
run_install
check "exit 2" test "$RC" -eq 2
check "says unknown" has "unknown option: --cask"
finish

# ---- piped: curl -fsSL https://intelbrew.sh | bash -s -- <flags> --------------------
# run_piped [env...]: like run_install, but the script arrives on stdin, as from curl:
#   cat "$PIPE_SRC" | bash -s -- "${INSTALL_ARGS[@]}"
# PIPE_SRC (default install.sh) is what is piped, PIPE_TRAILER is piped after it, and
# NO_CTTY=1 runs bash in a new session with no controlling terminal (CI, ssh without -t),
# so /dev/tty can't be opened. INTELBREW_YES defaults to 0 here: flags do the work.
run_piped() {
  local wrap=()
  [[ "${NO_CTTY:-0}" != 1 ]] || wrap=(/usr/bin/python3 -I -c 'import subprocess, sys
sys.exit(subprocess.run(sys.argv[1:], start_new_session=True, timeout=120).returncode)')
  OUT="$(set +o pipefail
    { cat "${PIPE_SRC:-$INSTALL}"; printf '%s' "${PIPE_TRAILER:-}"; } |
    ${wrap[@]+"${wrap[@]}"} env -i PATH="$STUBS:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$H" SHELL="${SH:-/bin/zsh}" \
      TMPDIR="$T" INTELBREW_PREFIX="$P" INTELBREW_YES=0 STUB_LOG="$LOG" USER="$(id -un)" \
      GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" "$@" \
      /bin/bash -s -- ${INSTALL_ARGS[@]+"${INSTALL_ARGS[@]}"} 2>&1)"
  RC=$?
}
fresh_ok() {  # a complete fresh install from the forks
  [[ "$RC" -eq 0 ]] && brew_at_fork_tag && remote_is "$FORK_URL" && grep -qxF "$LINE_REMOTE" "$H/.zshenv"
}
nothing_ran() {  # no stubbed command ran and nothing was written to HOME or the prefix
  [[ ! -s "$LOG" && -z "$(find "$H" "$P" -mindepth 1 -print -quit)" ]] && no_tmp_left
}
stdin_not_eaten() { [[ ! -s "$LOG.stdin" ]]; }

start "piped: --yes after bash -s -- does a fresh install"
INSTALL_ARGS=(--yes)
run_piped
check "installed" fresh_ok
check "flag seen (no prompt)" has "Proceed? (yes: --yes given)"
finish

start "piped: --help after bash -s -- prints the options"
INSTALL_ARGS=(--help)
run_piped
check "exit 0" test "$RC" -eq 0
check "shows --yes" has "--yes, INTELBREW_YES=1"
check "shows the piped form" has "bash -s -- --yes"
check "nothing ran" nothing_ran
finish

start "piped: answers come from INTELBREW_TTY_IN, not from the piped script"
printf 'n\nyes\n' >"$T/answers"   # casks: n, Proceed: yes
run_piped INTELBREW_TTY_IN="$T/answers" INTELBREW_TTY_OUT="$T/tty.out"
check "installed" fresh_ok
check "Proceed asked on the tty" grep -qF 'Proceed? Type "yes" to continue: ' "$T/tty.out"
finish

start "piped: [U]: the uninstaller reads its answer from the tty, not the script"
make_existing "$UPSTREAM_URL" upstream
printf 'U\nyes\ny\nn\nyes\n' >"$T/answers"   # U, confirm, uninstaller's y, casks: n, Proceed
run_piped INTELBREW_TTY_IN="$T/answers" INTELBREW_TTY_OUT="$T/tty.out"
check "uninstaller ran" logged "uninstaller --path $P"
check "then installed fresh" fresh_ok
finish

# A subprocess that reads stdin (git, brew, curl here; in real life sudo, a login shell's
# startup files...) must get /dev/null, not the rest of the piped script. The trailer
# stands in for "the rest of the script": an eating stub would capture it.
TRAILER=$'\necho TRAILER-READ-AS-SCRIPT\n'
start "piped: stdin-reading git/brew get nothing (fresh install)"
INSTALL_ARGS=(--yes); PIPE_TRAILER="$TRAILER"
run_piped STUB_EAT_STDIN=1
check "installed" fresh_ok
check "git/brew read nothing from stdin" stdin_not_eaten
PIPE_TRAILER=""
finish

start "piped: stdin-reading git/brew/curl/uninstaller get nothing ([U] path)"
make_existing "$UPSTREAM_URL" upstream
printf 'U\nyes\ny\nn\nyes\n' >"$T/answers"
PIPE_TRAILER="$TRAILER"
run_piped STUB_EAT_STDIN=1 INTELBREW_TTY_IN="$T/answers" INTELBREW_TTY_OUT="$T/tty.out"
check "uninstaller ran" logged "uninstaller --path $P"
check "installed" fresh_ok
check "nothing read from stdin" stdin_not_eaten
PIPE_TRAILER=""
finish

start "piped: stdin-reading git/brew get nothing (existing install, switched in place)"
make_existing "$UPSTREAM_URL" upstream
INSTALL_ARGS=(--yes); PIPE_TRAILER="$TRAILER"
run_piped STUB_EAT_STDIN=1
check "exit 0" test "$RC" -eq 0
check "switched" brew_at_fork_tag
check "brew update ran" logged "brew update"
check "nothing read from stdin" stdin_not_eaten
PIPE_TRAILER=""
finish

# No terminal at all: a new session has no controlling terminal, so /dev/tty can't be
# opened, exactly as in CI or under ssh without -t.
start "no tty at all (CI, ssh without -t): stops with a clear message, changes nothing"
NO_CTTY=1
run_piped
NO_CTTY=0
check "nonzero" test "$RC" -ne 0
check "says why and what to do" has "No terminal to ask for confirmation"
check "suggests --yes when piped" has "bash -s -- --yes"
check "did not time out" no_text "TimeoutExpired"
check "nothing ran" nothing_ran
finish

start "no tty at all, already set up, --yes: no cask tap, hint"
make_existing "$FORK_URL"
printf '%s\n' "$ALL3" >"$H/.zshenv"
before="$(snapshot)"
INSTALL_ARGS=(--yes); NO_CTTY=1
run_piped "${CUR_ENV[@]}"
NO_CTTY=0
check "exit 0" test "$RC" -eq 0
check "did not time out" no_text "TimeoutExpired"
check "hint" has "$CASK_HINT"
check "no cask tap" no_cask_tap
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "no tty at all, already set up, no --yes: stops before asking anything"
make_existing "$FORK_URL"
printf '%s\n' "$ALL3" >"$H/.zshenv"
NO_CTTY=1
run_piped "${CUR_ENV[@]}"
NO_CTTY=0
check "nonzero" test "$RC" -ne 0
check "says why" has "No terminal to ask for confirmation"
check "did not time out" no_text "TimeoutExpired"
check "no cask tap" no_cask_tap
finish

start "no tty at all, with --yes: installs"
INSTALL_ARGS=(--yes); NO_CTTY=1
run_piped
NO_CTTY=0
check "installed" fresh_ok
finish

# A download cut short must run nothing. Cut at several byte offsets (mid-line), and just
# before the final `main "$@"` line.
TRUNC="$ROOT/truncated.sh"
size="$(wc -c <"$INSTALL" | tr -d ' ')"
last_len="$(tail -n 1 "$INSTALL" | wc -c | tr -d ' ')"
for cut in $((size / 20)) $((size / 4)) $((size / 2)) $((size * 3 / 4)) $((size - 400)) $((size - last_len - 1)); do
  start "truncated download (first $cut of $size bytes) piped to bash: runs nothing"
  head -c "$cut" "$INSTALL" >"$TRUNC"
  INSTALL_ARGS=(--yes --casks); PIPE_SRC="$TRUNC"
  run_piped
  PIPE_SRC=""
  check "nothing ran" nothing_ran
  check "no installer output" bash -c '! grep -qE "^(==>|\+ |Error: |Warning: |=====)" <<<"$1"' _ "$OUT"
  check "nonzero, or silent success that did nothing" bash -c '[[ "$1" -ne 0 || -z "$2" ]]' _ "$RC" "$OUT"
  finish
done

# Cut inside the last line, right after "main": main runs, but WITHOUT the arguments,
# i.e. in its most cautious mode (it asks first), so with no terminal it just stops.
start "truncated inside the last line ('main' without \"\$@\"): asks, no tty: stops"
head -c "$((size - last_len + 4))" "$INSTALL" >"$TRUNC"
check "really ends in 'main'" test "$(tail -c 5 "$TRUNC")" = $'\nmain'
INSTALL_ARGS=(--yes --casks); PIPE_SRC="$TRUNC"; NO_CTTY=1
run_piped
PIPE_SRC=""; NO_CTTY=0
check "nonzero" test "$RC" -ne 0
check "stopped at the terminal check" has "No terminal to ask for confirmation"
check "nothing ran" nothing_ran
finish

# ---- user tests 2026-12-22 -------------------------------------------------------
no_tty="$ROOT/no-such-dir/tty"   # a terminal that can't be opened

start "usertest 1: Apple Silicon without a terminal is told it is Apple Silicon"
run_install INTELBREW_YES=0 INTELBREW_TTY_IN="$no_tty" STUB_ARCH=arm64
check "nonzero" test "$RC" -ne 0
check "says Apple Silicon" has "Apple Silicon"
check "does not blame the missing terminal" no_text "No terminal to ask for confirmation"
check "does not suggest --yes" no_text "pass --yes"
finish

start "usertest 1: Rosetta without a terminal is told it is Apple Silicon"
run_install INTELBREW_YES=0 INTELBREW_TTY_IN="$no_tty" STUB_TRANSLATED=1
check "nonzero" test "$RC" -ne 0
check "says Apple Silicon" has "Apple Silicon"
check "does not blame the missing terminal" no_text "No terminal to ask for confirmation"
finish

start "usertest 1: Intel Mac without a terminal still gets the terminal message"
run_install INTELBREW_YES=0 INTELBREW_TTY_IN="$no_tty"
check "nonzero" test "$RC" -ne 0
check "says no terminal" has "No terminal to ask for confirmation"
finish

start "usertest 2: switching an upstream brew points origin/HEAD at the fork's default branch"
make_existing "$UPSTREAM_URL" upstream
check "precondition: origin/HEAD is origin/main" test "$("$REAL_GIT" -C "$P/Homebrew" symbolic-ref refs/remotes/origin/HEAD)" = refs/remotes/origin/main
run_install
check "exit 0" test "$RC" -eq 0
check "origin/HEAD follows the fork's default branch" test "$("$REAL_GIT" -C "$P/Homebrew" symbolic-ref refs/remotes/origin/HEAD)" = refs/remotes/origin/intelbrew
check "ran set-head" logged "git -C $P/Homebrew remote set-head origin --auto"
check "set-head after the fetch" bash -c "a=\$(grep -n 'fetch --force --tags origin' '$LOG' | head -1 | cut -d: -f1); b=\$(grep -n 'remote set-head origin --auto' '$LOG' | head -1 | cut -d: -f1); [[ -n \$a && -n \$b && \$a -lt \$b ]]"
finish

start "usertest 2: the plan shows the origin/HEAD step"
make_existing "$UPSTREAM_URL" upstream
interactive 'S\nno\n'
check "plan shows set-head" has "git remote set-head origin --auto"
finish

start "usertest 2: set-head failing (offline) warns and carries on"
make_existing "$UPSTREAM_URL" upstream
run_install STUB_GIT_FAIL="remote set-head"
check "exit 0" test "$RC" -eq 0
check "warns about origin/HEAD" has "origin/HEAD"
check "brew at the fork tag" brew_at_fork_tag
check "brew update still ran" logged "brew update"
finish

start "usertest 3: Homebrew owned by another user: stops before any plan, changes nothing"
make_existing "$FORK_URL"
before="$(snapshot)"
run_install STUB_OWNER=someoneelse
check "nonzero" test "$RC" -ne 0
check "names the owner" has "belongs to user someoneelse"
check "says to run as that user" has "Run the installer as someoneelse"
check "says nothing was changed" has "Nothing was changed"
check "no plan" no_text "Plan:"
check "no wrong facts" no_text "origin ?"
check "no raw git fatal" no_text "not in a git directory"
check "no git probes of the repo" bash -c "! grep -qE '^git -C $P/Homebrew' '$LOG'"
check "tree unchanged" test "$before" = "$(snapshot)"
check "no profile written" test ! -e "$H/.zshenv"
finish

start "usertest 3: Homebrew owned by me is not refused"
make_existing "$FORK_URL"
run_install
check "exit 0" test "$RC" -eq 0
check "no owner message" no_text "belongs to user"
finish

start "usertest 3: fresh install needing sudo as a non-admin: says so up front"
mkdir -p "$P/lib"; chmod 555 "$P/lib"
run_install STUB_GROUPS="staff everyone localaccounts"
chmod 755 "$P/lib"
check "nonzero" test "$RC" -ne 0
check "says not an administrator" has "not an administrator"
check "no plan" no_text "Plan:"
check "no sudo attempt" bash -c "! grep -q '^sudo' '$LOG'"
check "no clone" test ! -e "$P/Homebrew"
finish

start "usertest 3: fresh install, admin, sudo needed: plan, no admin complaint"
mkdir -p "$P/lib"; chmod 555 "$P/lib"
interactive 'no\n' STUB_GROUPS="staff admin everyone"
chmod 755 "$P/lib"
check "no admin complaint" no_text "not an administrator"
check "plan shown" has "Plan:"
finish

start "usertest 3: fresh install needing no sudo: group check not made"
run_install STUB_GROUPS="staff everyone"
check "exit 0" test "$RC" -eq 0
check "no admin complaint" no_text "not an administrator"
finish

start "usertest 4: leftover dirs owned by someone else under the prefix are in the plan"
mkdir -p "$P/lib/python3.10/site-packages" "$P/lib/pkgconfig" "$P/lib/otherpkg" "$P/lib/python3.11/site-packages" "$P/share/man/man1" "$P/etc/bash_completion.d"
chmod 555 "$P/lib/python3.10/site-packages" "$P/lib/pkgconfig" "$P/lib/otherpkg" "$P/share/man/man1"
interactive 'no\n' STUB_GROUPS="staff admin everyone"
chmod 755 "$P/lib/python3.10/site-packages" "$P/lib/pkgconfig" "$P/lib/otherpkg" "$P/share/man/man1"
check "plan lists site-packages" has "$P/lib/python3.10/site-packages"
check "plan lists lib/pkgconfig" has "$P/lib/pkgconfig"
check "plan lists share/man/man1" has "$P/share/man/man1"
chown_line="$(grep -F 'change owner to' <<<"$OUT")"
check "writable site-packages not listed" bash -c '[[ "$1" != *"python3.11"* ]]' _ "$chown_line"
check "unrelated dir (lib/otherpkg) not touched" bash -c '[[ "$1" != *otherpkg* ]]' _ "$chown_line"
check "nothing deleted" test -d "$P/lib/python3.10/site-packages"
finish

start "usertest 4: the chown list is passed to sudo (non-recursive)"
# A sudo that works, logged, for this case only.
mkdir -p "$T/sudo-ok"
cat >"$T/sudo-ok/sudo" <<'SU'
#!/bin/bash
echo "sudo $*" >>"$STUB_LOG"
[[ "$1" == chown || "$1" == chmod ]] && exit 0   # pretend; no root in tests
exec "$@"
SU
chmod +x "$T/sudo-ok/sudo"
mkdir -p "$P/lib/python3.10/site-packages"; chmod 555 "$P/lib/python3.10/site-packages"
run_install STUB_GROUPS="staff admin everyone" PATH="$T/sudo-ok:$STUBS:/usr/bin:/bin:/usr/sbin:/sbin"
chmod 755 "$P/lib/python3.10/site-packages"
check "chown includes site-packages" bash -c "grep -E '^sudo chown .* $P/lib/python3.10/site-packages' '$LOG' | grep -qv -- ' -R '"
finish

start "usertest 5: README go-back steps repair origin/HEAD and drop the local intelbrew branch"
check "set-head step" grep -qF 'remote set-head origin --auto' "$HERE/../README.md"
check "branch -D step" grep -qF 'branch -D intelbrew' "$HERE/../README.md"
readme_steps() { awk '/How do I go back to upstream/{f=1} f' "$HERE/../README.md" | grep -oE 'set-url|set-head|branch -D|^brew update' | head -4 | tr '\n' ','; }
check "order: set-url, set-head, branch -D, update" test "$(readme_steps)" = "set-url,set-head,branch -D,brew update,"
finish

start "usertest 6: README explains bash non-interactive shells"
check "mentions bash -c, cron and ssh" bash -c 'grep -F "bash -c" "$1" | grep -q cron && grep -qF "ssh host" "$1"' _ "$HERE/../README.md"
check "mentions upstream API fallback" grep -qiE "falls? back to .*API" "$HERE/../README.md"
finish

start "usertest 7: two bash files: grammatical 'Already set up' line"
SH=/bin/bash run_install
SH=/bin/bash run_install
check "exit 0" test "$RC" -eq 0
check "'A and B have'" has "$H/.bash_profile and $H/.bashrc have all three settings"
check "no 'B has'" no_text ".bashrc has all three"
finish

start "usertest 7: one zsh file keeps 'has'"
run_install
run_install
check "'has'" has "$H/.zshenv has all three settings"
finish

start "review 2: an ancestor symlink (share/man -> outside) keeps the chown inside the prefix"
mkdir -p "$T/outside/man1" "$P/share"; chmod 555 "$T/outside/man1" "$T/outside"
ln -s "$T/outside" "$P/share/man"
mkdir -p "$P/lib/pkgconfig"; chmod 555 "$P/lib/pkgconfig"
interactive 'no\n' STUB_GROUPS="staff admin everyone"
chmod 755 "$T/outside" "$T/outside/man1" "$P/lib/pkgconfig"
chown_line="$(grep -F 'change owner to' <<<"$OUT")"
check "inside-prefix dir listed" bash -c '[[ "$1" == *"$2/lib/pkgconfig"* ]]' _ "$chown_line" "$P"
check "share/man/man1 not listed" bash -c '[[ "$1" != *share/man* ]]' _ "$chown_line"
finish

start "review 3: Homebrew owned by root: no 'run as root', gives the chown advice"
make_existing "$FORK_URL"
run_install STUB_OWNER=root
check "nonzero" test "$RC" -ne 0
check "says root unsupported" has "owned by root, which Homebrew doesn't support"
check "advice" has "sudo chown -R \"$(id -un):admin\" \"$P/Homebrew\""
check "run again" has "run this installer again"
check "not 'as root'" no_text "Run the installer as root"
check "never runs sudo" bash -c "! grep -q '^sudo' '$LOG'"
finish

start "review 5: dsmemberutil says admin though id -Gn lacks it: no complaint"
mkdir -p "$P/lib"; chmod 555 "$P/lib"
interactive 'no\n' STUB_GROUPS="staff everyone" STUB_DSMEMBER=yes
chmod 755 "$P/lib"
check "no admin complaint" no_text "not an administrator"
check "plan shown" has "Plan:"
finish

start "review 5: dsmemberutil says not admin though id -Gn has it: complaint"
mkdir -p "$P/lib"; chmod 555 "$P/lib"
run_install STUB_GROUPS="staff admin everyone" STUB_DSMEMBER=no
chmod 755 "$P/lib"
check "says not an administrator" has "not an administrator"
finish

start "review 4: developer-mode warning names the devcmdrun unset command"
make_existing "$UPSTREAM_URL"
run_install STUB_UPDATE_BREW_REF="$BREW_FORK_MAIN"
check "names it" has 'config --unset homebrew.devcmdrun'
finish

start "review 1: set-head failing is not fatal and is shown like a command"
make_existing "$UPSTREAM_URL" upstream
run_install STUB_GIT_FAIL="remote set-head"
check "exit 0" test "$RC" -eq 0
check "printed as a command" has "+ git -C $P/Homebrew remote set-head origin --auto"
check "warning" has "Could not update origin/HEAD"
check "carried on to brew update" logged "brew update"
finish

start "detach: fresh install sets autoDetach false in the brew repo and core, before brew update"
run_install
check "exit 0" test "$RC" -eq 0
for r in "$P/Homebrew" "$(core_dir)"; do
  check "maintenance.autoDetach false in $(basename "$r")" test "$("$REAL_GIT" -C "$r" config --local --get maintenance.autoDetach)" = false
  check "gc.autoDetach false in $(basename "$r")" test "$("$REAL_GIT" -C "$r" config --local --get gc.autoDetach)" = false
done
check "set when brew update ran" logged "updatecfg brew=false core=false"
check "plan shows it" has "git config maintenance.autoDetach false and gc.autoDetach false"
before="$(snapshot)"; : >"$LOG"
run_install
check "re-run: nothing to change" has "Nothing to change"
check "re-run: no git config writes" bash -c "! grep -qE 'config (maintenance|gc)\.autoDetach false' '$LOG'"
check "re-run: no change" test "$before" = "$(snapshot)"
finish

start "detach: already-set-up install missing the setting: a small listed change, then idempotent"
NO_DETACH_CFG=1 make_existing "$FORK_URL"
run_install
check "exit 0" test "$RC" -eq 0
check "not 'Nothing to change'" no_text "Nothing to change"
check "plan lists brew repo" has "in $P/Homebrew: git config maintenance.autoDetach false"
check "plan lists core" has "in $(core_dir): git config maintenance.autoDetach false"
check "brew set" test "$("$REAL_GIT" -C "$P/Homebrew" config --local --get maintenance.autoDetach)" = false
check "core gc set" test "$("$REAL_GIT" -C "$(core_dir)" config --local --get gc.autoDetach)" = false
check "no brew update just for this" bash -c "! grep -q '^brew update' '$LOG'"
run_install
check "re-run: nothing to change" has "Nothing to change"
finish

start "detach: switch and tap paths set it in the core repo"
NO_DETACH_CFG=1 make_existing "$UPSTREAM_URL"
run_install
check "exit 0" test "$RC" -eq 0
check "core (switched) gc.autoDetach" test "$("$REAL_GIT" -C "$(core_dir)" config --local --get gc.autoDetach)" = false
check "brew (checkout) maintenance.autoDetach" test "$("$REAL_GIT" -C "$P/Homebrew" config --local --get maintenance.autoDetach)" = false
finish

start "detach: API-mode install (core tapped by the installer) gets it too"
NO_DETACH_CFG=1 make_existing none
run_install
check "exit 0" test "$RC" -eq 0
check "tapped core" test "$("$REAL_GIT" -C "$(core_dir)" config --local --get maintenance.autoDetach)" = false
finish

start "detach: homebrew/cask tapped by the installer gets it right after the tap"
run_install INTELBREW_CASKS=1
check "exit 0" test "$RC" -eq 0
cask="$(dirname "$(core_dir)")/homebrew-cask"
check "cask maintenance.autoDetach" test "$("$REAL_GIT" -C "$cask" config --local --get maintenance.autoDetach)" = false
check "cask gc.autoDetach" test "$("$REAL_GIT" -C "$cask" config --local --get gc.autoDetach)" = false
check "plan line for cask" has "in $cask: git config maintenance.autoDetach false"
finish

start "detach: already-tapped homebrew/cask without it: small change, then idempotent"
make_existing "$FORK_URL"
cask="$(dirname "$(core_dir)")/homebrew-cask"
"$REAL_GIT" init -q "$cask"
run_install INTELBREW_CASKS=0
check "exit 0" test "$RC" -eq 0
check "not 'Nothing to change'" no_text "Nothing to change"
check "plan line for cask" has "in $cask: git config maintenance.autoDetach false"
check "cask set" test "$("$REAL_GIT" -C "$cask" config --local --get gc.autoDetach)" = false
run_install INTELBREW_CASKS=0
check "re-run: nothing to change" has "Nothing to change"
finish

# ---- VM2 retest 2026-12-22 -----------------------------------------------------
start "retest 1: unwritable non-standard dirs are warned about, never chowned"
mkdir -p "$P/etc/openssl@4/certs" "$P/var/homebrew/locks" "$P/etc/writable-ok"
chmod 555 "$P/etc/openssl@4" "$P/var/homebrew/locks"
printf '%s\totheruser\n' "$P/etc/openssl@4" "$P/var/homebrew/locks" >"$T/owners"
interactive 'no\n' STUB_GROUPS="staff admin everyone" STUB_OWNERS="$T/owners"
chmod 755 "$P/etc/openssl@4" "$P/var/homebrew/locks"
check "WARNING in the plan" has "WARNING: 2 more directories under $P are not writable by"
check "names openssl@4" has "$P/etc/openssl@4"
check "names var/homebrew/locks" has "$P/var/homebrew/locks"
check "gives the chown command" has "sudo chown -R \"$(id -un)\":admin"
check "says installs will fail" has "will fail"
check "writable dir not named" no_text "writable-ok"
check "not in the chown list" bash -c '! grep -F "change owner to" <<<"$1" | grep -q openssl' _ "$OUT"
check "no sudo run" bash -c "! grep -q '^sudo' '$LOG'"
check "dirs still there" test -d "$P/etc/openssl@4/certs"
finish

start "retest 1: more than 10: names 10 and counts the rest"
: >"$T/owners"
for i in 01 02 03 04 05 06 07 08 09 10 11 12; do mkdir -p "$P/etc/leftover$i"; chmod 555 "$P/etc/leftover$i"; printf "%s\totheruser\n" "$P/etc/leftover$i" >>"$T/owners"; done
interactive 'no\n' STUB_GROUPS="staff admin everyone" STUB_OWNERS="$T/owners"
chmod 755 "$P"/etc/leftover*
check "count" has "WARNING: 12 more directories"
check "and 2 more" has "and 2 more"
check "screen list capped at 10" test "$(grep -c "^      $P/etc/leftover" <<<"$OUT")" = 10
check "chown command covers all 12, incl. ones not shown" bash -c 'l="$(grep "sudo chown -R" <<<"$1")"; [[ $(grep -o "leftover[0-9][0-9]" <<<"$l" | sort -u | wc -l) -eq 12 ]]' _ "$OUT"
finish

start "retest 1: nothing foreign: no warning"
mkdir -p "$P/etc/fine"
run_install
check "no warning" no_text "WARNING:"
finish

start "retest 2: a mode-000 dir (can't be entered) is still listed"
mkdir -p "$P/lib/pkgconfig"; chmod 000 "$P/lib/pkgconfig"
interactive 'no\n' STUB_GROUPS="staff admin everyone"
chmod 755 "$P/lib/pkgconfig"
check "listed for chown" bash -c 'grep -F "change owner to" <<<"$1" | grep -qF "$2/lib/pkgconfig"' _ "$OUT" "$P"
finish

start "retest 2: a dir that can't be entered behind a symlinked ancestor is skipped"
mkdir -p "$T/outside/man1" "$P/share"; chmod 000 "$T/outside/man1"
ln -s "$T/outside" "$P/share/man"
interactive 'no\n' STUB_GROUPS="staff admin everyone"
chmod 755 "$T/outside/man1"
check "plan shown" has "Plan:"
check "not listed for chown" bash -c '! grep -F "change owner to" <<<"$1" | grep -qF share/man' _ "$OUT"
finish

start "retest 3: README/installer grep commands have no zsh-glob trap"
check "README: explicit list, 2>/dev/null" grep -qF 'grep -n HOMEBREW_ ~/.zshenv ~/.zprofile ~/.zshrc ~/.zlogin ~/.bash_profile ~/.bash_login ~/.bashrc ~/.profile 2>/dev/null' "$HERE/../README.md"
check "no ~/.z* glob in README, docs, install.sh" bash -c '! grep -nF "~/.z*" "$1"/README.md "$1"/docs/*.md "$1"/install.sh' _ "$HERE/.."
check "no ~/.bash* glob" bash -c '! grep -nF "~/.bash*" "$1"/README.md "$1"/docs/*.md "$1"/install.sh' _ "$HERE/.."
finish

start "review: only the topmost unwritable dir of a subtree; Cellar only to the kegs"
mkdir -p "$P/etc/top/sub/deeper" "$P/Cellar"
chmod 555 "$P/etc/top/sub/deeper"; chmod 555 "$P/etc/top/sub"; chmod 555 "$P/etc/top"
for i in $(seq 1 300); do mkdir -p "$P/Cellar/keg$i/1.0/bin"; chmod 555 "$P/Cellar/keg$i/1.0"; done
printf '%s\totheruser\n' "$P/etc/top" "$P/etc/top/sub" "$P/etc/top/sub/deeper" >"$T/owners"
t0=$SECONDS
interactive 'no\n' STUB_GROUPS="staff admin everyone" STUB_OWNERS="$T/owners"
elapsed=$((SECONDS - t0))
chmod -R 755 "$P/etc/top" "$P/Cellar" 2>/dev/null
check "1 directory reported" has "WARNING: 1 more directory"
check "topmost named" has "$P/etc/top"
check "child not named" no_text "etc/top/sub"
check "kegs' insides never reported" no_text "keg1/1.0"
check "300-keg Cellar scanned quickly" test "$elapsed" -lt 20
finish

start "review: name with a space, root vs other-user split, outside path absent"
mkdir -p "$P/etc/my leftover" "$P/etc/rootdir" "$P/etc/minedir" "$T/outside-dir" "$P/share"
chmod 555 "$P/etc/my leftover" "$P/etc/rootdir" "$P/etc/minedir" "$T/outside-dir"
ln -s "$T/outside-dir" "$P/share/linked"
printf '%s\t%s\n' "$P/etc/my leftover" otheruser "$P/etc/rootdir" root >"$T/owners"
interactive 'no\n' STUB_GROUPS="staff admin everyone" STUB_OWNERS="$T/owners"
chmod 755 "$P/etc/my leftover" "$P/etc/rootdir" "$P/etc/minedir" "$T/outside-dir"
check "3 reported" has "WARNING: 3 more directories"
chown_cmd="$(grep -A1 'To fix, if they are Homebrew' <<<"$OUT" | tail -1)"
check "chown command has the other user's dir, quoted for a space" bash -c '[[ "$1" == *"my\ leftover"* ]]' _ "$chown_cmd"
check "chown command lacks the root dir" bash -c '[[ "$1" != *rootdir* ]]' _ "$chown_cmd"
check "chown command lacks my own dir" bash -c '[[ "$1" != *minedir* ]]' _ "$chown_cmd"
check "root dir listed separately, no chown for it" has "Owned by root; may belong to other software; check before changing"
check "own dir gets chmod, not chown" has "chmod -R u+w"
check "outside path absent" no_text "outside-dir"
finish

start "review: accepting the plan chowns only the plan's dirs, never the warned ones"
mkdir -p "$T/sudo-ok" "$P/lib/pkgconfig" "$P/etc/leftover"
cat >"$T/sudo-ok/sudo" <<'SU'
#!/bin/bash
echo "sudo $*" >>"$STUB_LOG"
[[ "$1" == chown || "$1" == chmod ]] && exit 0
exec "$@"
SU
chmod +x "$T/sudo-ok/sudo"
chmod 555 "$P/lib/pkgconfig" "$P/etc/leftover"
printf '%s\totheruser\n' "$P/etc/leftover" >"$T/owners"
run_install STUB_GROUPS="staff admin everyone" STUB_OWNERS="$T/owners" PATH="$T/sudo-ok:$STUBS:/usr/bin:/bin:/usr/sbin:/sbin"
chmod 755 "$P/lib/pkgconfig" "$P/etc/leftover"
check "exit 0" test "$RC" -eq 0
check "chowned the plan's dir" bash -c "grep -E '^sudo chown .*$P/lib/pkgconfig' '$LOG' | grep -q ."
check "never touched the warned dir" bash -c "! grep -q '^sudo.*etc/leftover' '$LOG'"
check "no recursive chown run" bash -c "! grep -qE '^sudo chown -R' '$LOG'"
finish

# ---- Astra round 1 (2026-12-22) ----
start "astra: [U] with the brew fork unreachable: refuses before uninstalling"
make_existing "$FORK_URL" upstream
before="$(snapshot)"
interactive 'U\nyes\ny\n' STUB_GIT_FAIL="ls-remote --tags $BREW_FORK"
check "nonzero" test "$RC" -ne 0
check "says the fork is unreachable" has "Could not reach $BREW_FORK, so the old Homebrew was NOT uninstalled"
check "uninstaller not downloaded" bash -c "! grep -q '^curl' '$LOG'"
check "uninstaller not run" bash -c "! grep -q '^uninstaller' '$LOG'"
check "old brew still there" test -e "$P/bin/brew"
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "astra: [U] with the core fork unreachable: refuses before uninstalling"
make_existing "$FORK_URL" upstream
before="$(snapshot)"
interactive 'U\nyes\ny\n' STUB_GIT_FAIL="ls-remote --heads $FORK_URL"
check "nonzero" test "$RC" -ne 0
check "says core is unreachable" has "Could not reach $FORK_URL, so the old Homebrew was NOT uninstalled"
check "uninstaller not run" bash -c "! grep -q '^uninstaller' '$LOG'"
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "astra: core fetch fails mid-switch, then a retry really switches core"
make_existing "$UPSTREAM_URL"
old_head="$("$REAL_GIT" -C "$(core_dir)" rev-parse HEAD)"
check "fixture core is not the fork's main" test "$old_head" != "$FORK_MAIN"
run_install STUB_GIT_FAIL="$(core_dir) fetch --force"
check "first run fails" test "$RC" -ne 0
check "first run left core's origin alone" remote_is "$UPSTREAM_URL"
: >"$LOG"
run_install
check "retry exit 0" test "$RC" -eq 0
check "retry switched core" logged "git -C $(core_dir) fetch --force $FORK_URL"
check "core at the fork's main" test "$("$REAL_GIT" -C "$(core_dir)" rev-parse HEAD)" = "$FORK_MAIN"
check "core origin is the fork" remote_is "$FORK_URL"
finish

start "astra: core clone with no origin remote is switched, not a raw git error"
make_existing "$UPSTREAM_URL" upstream
"$REAL_GIT" -C "$(core_dir)" remote remove origin
run_install
check "exit 0" test "$RC" -eq 0
check "core origin is the fork" remote_is "$FORK_URL"
check "core at the fork's main" test "$("$REAL_GIT" -C "$(core_dir)" rev-parse HEAD)" = "$FORK_MAIN"
finish

start "astra: shallow homebrew-cask is refused before anything changes"
make_existing "$UPSTREAM_URL" upstream
"$REAL_GIT" clone -q --depth=1 "file://$ROOT/upstream.git" "$(cask_tap_dir)"
before="$(snapshot)"
run_install
check "nonzero" test "$RC" -ne 0
check "says cask is shallow" has "homebrew-cask is a shallow clone"
check "gives the unshallow command" has "fetch --unshallow"
check "nothing changed" test "$before" = "$(snapshot)"
check "brew origin untouched" test "$(brew_origin)" = "$BREW_UP_URL"
finish

start "astra: ~/.zprofile symlinked to ~/.zshenv: all three settings survive"
make_existing "$UPSTREAM_URL" upstream
printf 'export HOMEBREW_NO_INSTALL_FROM_API=0\n' >"$H/.zshenv"
ln -s .zshenv "$H/.zprofile"
run_install
check "exit 0" test "$RC" -eq 0
check "still a symlink" test -L "$H/.zprofile"
check "API line rewritten" grep -qxF "$LINE_API" "$H/.zshenv"
check "core remote line present" grep -qxF "$LINE_REMOTE" "$H/.zshenv"
check "brew remote line present" grep -qxF "$LINE_BREW" "$H/.zshenv"
check "each setting once" test "$(grep -c HOMEBREW_ "$H/.zshenv")" -eq 3
finish

start "astra: Xcode without the standalone CLT: warns that source builds need them"
mkdir -p "$T/Xcode.app/Contents/Developer"
run_install STUB_XCODE_SELECT="$T/Xcode.app/Contents/Developer" STUB_PKGUTIL=no INTELBREW_CLT_DIR="$T/no-clt"
check "exit 0" test "$RC" -eq 0
check "warns" has "Only full Xcode is installed, not the standalone Command Line Tools"
finish

start "astra: CLT installed: no Xcode-only warning"
run_install INTELBREW_CLT_DIR="$T/no-clt"
check "exit 0" test "$RC" -eq 0
check "no warning" not_has "Only full Xcode"
check "no other-brew warning" not_has "Plain \`brew\` in this shell runs"
finish

start "astra: Xcode selected but the CLT receipt present: no warning"
mkdir -p "$T/Xcode.app/Contents/Developer"
run_install STUB_XCODE_SELECT="$T/Xcode.app/Contents/Developer" STUB_PKGUTIL=yes INTELBREW_CLT_DIR="$T/no-clt"
check "exit 0" test "$RC" -eq 0
check "no warning" not_has "Only full Xcode"
finish

start "astra: Xcode selected, CLT directory present without a receipt: no warning"
mkdir -p "$T/Xcode.app/Contents/Developer" "$T/clt/usr/bin"; printf '#!/bin/sh\n' >"$T/clt/usr/bin/git"; chmod +x "$T/clt/usr/bin/git"
run_install STUB_XCODE_SELECT="$T/Xcode.app/Contents/Developer" STUB_PKGUTIL=no INTELBREW_CLT_DIR="$T/clt"
check "exit 0" test "$RC" -eq 0
check "no warning" not_has "Only full Xcode"
finish

start "astra: the installed brew itself first on PATH (other spelling): no warning"
make_existing "$UPSTREAM_URL" upstream
run_install PATH="$P/bin/:$STUBS:/usr/bin:/bin:/usr/sbin:/sbin"
check "exit 0" test "$RC" -eq 0
check "no other-brew warning" not_has "Plain \`brew\` in this shell runs"
finish

start "astra: another brew earlier on PATH: warned at the end"
make_existing "$UPSTREAM_URL" upstream
mkdir -p "$T/otherbrew"; printf '#!/bin/bash\nexit 0\n' >"$T/otherbrew/brew"; chmod +x "$T/otherbrew/brew"
run_install PATH="$T/otherbrew:$STUBS:/usr/bin:/bin:/usr/sbin:/sbin"
check "exit 0" test "$RC" -eq 0
check "warns which brew runs" has "Plain \`brew\` in this shell runs $T/otherbrew/brew, not $P/bin/brew"
finish

start "astra: git status failing in core is not read as clean"
make_existing "$UPSTREAM_URL" upstream
"$REAL_GIT" -C "$(core_dir)" config status.showUntrackedFiles never   # invalid: git status exits 128
echo "local edit" >>"$(core_dir)/README.md"
before="$(snapshot)"
run_install
check "nonzero" test "$RC" -ne 0
check "says git status failed" has "git status failed in $(core_dir)"
check "local edit kept" grep -q "local edit" "$(core_dir)/README.md"
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "astra: git status failing in Homebrew/brew is not read as clean"
make_existing "$UPSTREAM_URL" upstream
"$REAL_GIT" -C "$P/Homebrew" config status.showUntrackedFiles never
before="$(snapshot)"
run_install
check "nonzero" test "$RC" -ne 0
check "says git status failed" has "git status failed in $P/Homebrew"
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "astra: the plan's profile diff shows no neighbouring lines"
make_existing "$UPSTREAM_URL" upstream
printf 'export PRIVATE_TOKEN=do-not-print-me\nexport HOMEBREW_NO_INSTALL_FROM_API=0\nexport OTHER=also-private\n' >"$H/.zshenv"
interactive 'S\nn\nno\n'   # switch, casks: n, Proceed: no
check "plan shows the rewritten line" has "+export HOMEBREW_NO_INSTALL_FROM_API=1"
check "token line not printed" no_text "do-not-print-me"
check "other neighbour not printed" no_text "also-private"
finish

# ---- survey 2026-12-23 (VM2): fish, interrupted core tap, partial Homebrew ----------
FISH_CONF_REL=".config/fish/conf.d/intelbrew.fish"
start "fish: writes conf.d/intelbrew.fish, probes see all three, rerun no change"
SH="$STUBS/fish" run_install
check "exit 0" test "$RC" -eq 0
check "conf.d file has the remote" grep -qxF "$LINE_REMOTE" "$H/$FISH_CONF_REL"
check "conf.d file has API" grep -qxF "$LINE_API" "$H/$FISH_CONF_REL"
check "conf.d file has brew remote" grep -qxF "$LINE_BREW" "$H/$FISH_CONF_REL"
check "no unrecognised warning" not_has "Unrecognised login shell"
check "login fish sees all three" has "Checked: a new login fish shell sees all three settings."
check "nonlogin fish sees all three" has "Checked: a new nonlogin fish shell sees all three settings."
check "no zsh files" test ! -e "$H/.zshenv"
before="$(snapshot)"
SH="$STUBS/fish" run_install
check "re-run: nothing to change" has "Nothing to change"
check "re-run: no change" test "$before" = "$(snapshot)"
finish

start "fish with XDG_CONFIG_HOME: file goes under it"
SH="$STUBS/fish" run_install XDG_CONFIG_HOME="$H/xdg"
check "exit 0" test "$RC" -eq 0
check "file under XDG_CONFIG_HOME" grep -qxF "$LINE_REMOTE" "$H/xdg/fish/conf.d/intelbrew.fish"
check "also under ~/.config (a new terminal may lack XDG_CONFIG_HOME)" grep -qxF "$LINE_REMOTE" "$H/$FISH_CONF_REL"
check "probe without it" has "Checked: a new nonlogin fish shell sees all three settings."
check "probe with it" has "Checked: a new nonlogin fish shell with XDG_CONFIG_HOME=$H/xdg sees all three settings."
finish

start "core tap whose HEAD does not resolve but has refs: no repair, nothing changed"
make_existing "$FORK_URL"
"$REAL_GIT" -C "$(core_dir)" symbolic-ref HEAD refs/heads/gone
echo "local edit" >>"$(core_dir)/Formula.rb"
before="$(snapshot)"
run_install
check "nonzero" test "$RC" -ne 0
check "says git cannot read" has "git cannot read the current commit"
check "no repair planned" not_has "an earlier download was interrupted"
check "local edit kept" grep -q "local edit" "$(core_dir)/Formula.rb"
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "interrupted core tap with the upstream origin: plan names the origin change"
make_existing none
"$REAL_GIT" init -q "$(core_dir)"
"$REAL_GIT" -C "$(core_dir)" remote add origin "$UPSTREAM_URL"
run_install
check "exit 0" test "$RC" -eq 0
check "plan names the origin change" has "set origin to $FORK_URL (was $UPSTREAM_URL)"
check "origin fork" remote_is "$FORK_URL"
check "core at fork main" test "$("$REAL_GIT" -C "$(core_dir)" rev-parse HEAD)" = "$FORK_MAIN"
finish

start "Homebrew/ with history but an unresolvable HEAD and no bin/brew link: no rm advice"
"$REAL_GIT" clone -q "$BREW_FORK" "$P/Homebrew"
"$REAL_GIT" -C "$P/Homebrew" symbolic-ref HEAD refs/heads/gone
run_install
check "nonzero" test "$RC" -ne 0
check "no rm advice" not_has "rm -rf"
check "generic partial message" has "partial Homebrew"
finish

start "interrupted brew tap homebrew/core (no commits): re-run finishes it"
make_existing none
"$REAL_GIT" init -q "$(core_dir)"
"$REAL_GIT" -C "$(core_dir)" remote add origin "$FORK_URL"
run_install
check "exit 0" test "$RC" -eq 0
check "plan names the interrupted download" has "an earlier download was interrupted"
check "core at fork main" test "$("$REAL_GIT" -C "$(core_dir)" rev-parse HEAD)" = "$FORK_MAIN"
check "origin fork" remote_is "$FORK_URL"
check "not 'already set up'" not_has "Already set up"
check "no blank Verified" not_has "$FORK_URL ())"
finish

start "core tap left with no commits after setup: verify fails loudly"
make_existing none
run_install STUB_TAP_UNBORN=1
check "nonzero" test "$RC" -ne 0
check "says no commits" has "has no commits"
check "says FAILED" has "Setup FAILED"
finish

start "Homebrew cloned but bin/brew never linked: names the ln -s"
"$REAL_GIT" clone -q "$BREW_FORK" "$P/Homebrew"
"$REAL_GIT" -C "$P/Homebrew" checkout -q --force -B stable refs/tags/7.0.11
before="$(snapshot)"
run_install
check "nonzero" test "$RC" -ne 0
check "names the ln -s" has "ln -s ../Homebrew/bin/brew \"$P/bin/brew\""
check "nothing changed" test "$before" = "$(snapshot)"
finish

start "Homebrew/.git with no commits (clone killed): names the rm"
"$REAL_GIT" init -q "$P/Homebrew"
"$REAL_GIT" -C "$P/Homebrew" remote add origin "$BREW_FORK"
before="$(snapshot)"
run_install
check "nonzero" test "$RC" -ne 0
check "names the rm of .git only (the prefix folder may not be the user's to remove)" has "rm -rf \"$P/Homebrew/.git\""
check "nothing changed" test "$before" = "$(snapshot)"
# Following the advice must work without sudo and lead to a normal install.
"$REAL_GIT" -C "$P/Homebrew" rev-parse --git-dir >/dev/null && rm -rf "$P/Homebrew/.git"
run_install
check "after the advice: installs" fresh_ok
finish

# ---- Copilot audit 2026-12-23 ---------------------------------------------------
# A stand-in for GNU coreutils' stat first on PATH: -f means "filesystem status", so
# `stat -f %Su X` prints a block of filesystem text for X and exits 1.
gnu_stat_path() {  # sets GNU_PATH: a PATH with that stat first
  mkdir -p "$T/gnubin"
  cat >"$T/gnubin/stat" <<'G'
#!/bin/bash
if [[ "$1" == -f || "$1" == -L && "$2" == -f ]]; then
  echo "stat: cannot read file system information for '%Su': No such file or directory" >&2
  printf '  File: "%s"\n    ID: 0 Namelen: 255     Type: apfs\n' "${!#}"; exit 1
fi
exec /usr/bin/stat "$@"
G
  chmod +x "$T/gnubin/stat"
  GNU_PATH="$T/gnubin:$STUBS:/usr/bin:/bin:/usr/sbin:/sbin"
}

start "audit 1: GNU stat first on PATH: existing Homebrew of mine is not 'owned by another user'"
make_existing "$FORK_URL"
gnu_stat_path
run_install PATH="$GNU_PATH" INTELBREW_STAT=/usr/bin/stat "${CUR_ENV[@]}"
check "exit 0" test "$RC" -eq 0
check "no owner message" no_text "belongs to user"
check "no filesystem text" no_text "Namelen"
finish

start "audit 1: GNU stat first on PATH: my own unwritable dir is not listed as another user's"
mkdir -p "$P/lib/otherpkg"; chmod 555 "$P/lib/otherpkg"
gnu_stat_path
interactive 'no\n' PATH="$GNU_PATH" INTELBREW_STAT=/usr/bin/stat STUB_GROUPS="staff admin everyone"
chmod 755 "$P/lib/otherpkg"
check "plan shown" has "Plan:"
check "not 'owned by another user'" no_text "Owned by another user"
check "no sudo chown -R advice" no_text "sudo chown -R"
check "no filesystem text" no_text "Namelen"
finish

start "audit 3: unwritable startup file: stops before any change"
printf '# mine\n' >"$H/.zshenv"; chmod 444 "$H/.zshenv"
before="$(snapshot)"
run_install
chmod 644 "$H/.zshenv"
check "nonzero" test "$RC" -ne 0
check "names the file" has "Can't write $H/.zshenv"
check "gives the three lines" has "$LINE_REMOTE"
check "says nothing was changed" has "Nothing was changed"
check "no clone, no brew, no sudo" bash -c '! grep -qE "^(git clone|brew|sudo)" "$1"' _ "$LOG"
check "no prefix content created" test ! -e "$P/Homebrew"
check "tree unchanged" test "$before" = "$(snapshot)"
finish

start "audit 3: startup file can't be created (home not writable): stops before any change"
chmod 555 "$H"
run_install
chmod 755 "$H"
check "nonzero" test "$RC" -ne 0
check "names the file" has "Can't write $H/.zshenv"
check "no clone" test ! -e "$P/Homebrew"
check "no sudo" bash -c '! grep -q "^sudo" "$1"' _ "$LOG"
finish

start "audit 3: existing install, unwritable startup file: nothing touched"
make_existing "$UPSTREAM_URL" upstream
printf '# mine\n' >"$H/.zshenv"; chmod 444 "$H/.zshenv"
before="$(snapshot)"
run_install
chmod 644 "$H/.zshenv"
check "nonzero" test "$RC" -ne 0
check "names the file" has "Can't write $H/.zshenv"
check "brew not switched" test "$(brew_origin)" = "$BREW_UP_URL"
check "tree unchanged" test "$before" = "$(snapshot)"
finish

start "audit 4a: global clone.defaultRemoteName does not leave brew without origin"
cp "$GIT_CONFIG_GLOBAL" "$T/gitconfig"
"$REAL_GIT" config --file "$T/gitconfig" clone.defaultRemoteName upstream
run_install GIT_CONFIG_GLOBAL="$T/gitconfig"
check "fresh install ok" fresh_ok
check "origin is the fork" test "$(brew_origin)" = "$BREW_FORK"
finish

start "audit 4b: global core.autocrlf=true does not put CRs in bin/brew"
cp "$GIT_CONFIG_GLOBAL" "$T/gitconfig"
"$REAL_GIT" config --file "$T/gitconfig" core.autocrlf true
run_install GIT_CONFIG_GLOBAL="$T/gitconfig"
check "fresh install ok" fresh_ok
check "bin/brew has no CR" test "$(tr -cd '\r' <"$P/Homebrew/bin/brew" | wc -c | tr -d ' ')" = 0
finish

start "audit 5: GIT_DIR in the environment (existing install): Homebrew's repos are still the ones inspected"
make_existing "$UPSTREAM_URL" upstream
"$REAL_GIT" init -q "$T/dotfiles"
printf 'x\n' >"$T/dotfiles/f"; "$REAL_GIT" -C "$T/dotfiles" add f
run_install GIT_DIR="$T/dotfiles/.git" GIT_WORK_TREE="$T/dotfiles"
check "exit 0" test "$RC" -eq 0
check "no false uncommitted-changes" no_text "uncommitted changes"
check "brew on the fork tag" brew_at_fork_tag
check "the user's repo got no config" bash -c '! grep -q autoDetach "$1"' _ "$T/dotfiles/.git/config"
finish

start "audit 5: GIT_DIR in the environment (fresh install)"
"$REAL_GIT" init -q "$T/dotfiles"
run_install GIT_DIR="$T/dotfiles/.git" GIT_WORK_TREE="$T/dotfiles"
check "fresh install ok" fresh_ok
check "the user's repo got no config" bash -c '! grep -q autoDetach "$1"' _ "$T/dotfiles/.git/config"
finish

start "audit 6: brew.env last line without newline: brew's own loop skips it too (NOT REAL)"
printf 'HOMEBREW_CORE_GIT_REMOTE=https://mirror/x' >"$T/env-nonl"
# bin/brew export_homebrew_env_file: plain `while read -r line`, no `|| [[ -n $line ]]`.
n=0; while read -r _; do n=$((n + 1)); done <"$T/env-nonl"
check "an unterminated last line is not read by that loop" test "$n" = 0
finish

start "audit 7: brew update fails (a tap of mine can't be fetched): verification and closing notes still run"
run_install STUB_UPDATE_FAIL=1
check "exit 0" test "$RC" -eq 0
check "warns, not silent" has "brew update reported errors"
check "core verified" has "Verified: homebrew/core origin is"
check "closing note" has "Intelbrew is set up"
check "brew on the fork tag" brew_at_fork_tag
finish

start "audit 7: brew update fails and core is wrong after it: still FAILED"
run_install STUB_UPDATE_FAIL=1 STUB_UPDATE_ORIGIN="$UPSTREAM_URL"
check "nonzero" test "$RC" -ne 0
check "says FAILED" has "Setup FAILED"
finish

start "audit 8: USER stale: the plan and the chown name the real account"
run_install USER=stale-account-xyz
check "plan names the real account" has "owned by $(id -un):admin"
check "stale name never shown" no_text "stale-account-xyz"
finish

start "audit 8: USER unset (cron, env -i): no 'unbound variable'"
OUT="$(env -i PATH="$STUBS:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$H" SHELL=/bin/zsh TMPDIR="$T" INTELBREW_PREFIX="$P" \
  INTELBREW_YES=1 STUB_LOG="$LOG" INTELBREW_STAT="$STUBS/stat" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" \
  /bin/bash "$INSTALL" </dev/null 2>&1)"; RC=$?
check "no unbound variable" no_text "unbound variable"
check "fresh install ok" fresh_ok
finish

start "audit 9: interrupted core switch (marker, half-written tree) is finished, not blamed on the user"
make_existing "$UPSTREAM_URL" upstream
printf 'half written\n' >>"$(core_dir)/Formula.rb"
run_install
check "control: without the marker it is the user's change: refused" has "has uncommitted changes"
finish

start "audit 9: interrupted core switch with the marker: the re-run finishes it"
make_existing "$UPSTREAM_URL"
printf 'half written\n' >>"$(core_dir)/Formula.rb"
"$REAL_GIT" -C "$(core_dir)" config intelbrew.switching true
run_install
check "exit 0" test "$RC" -eq 0
check "core switched to the fork" remote_is "$FORK_URL"
check "core at the fork's main" test "$("$REAL_GIT" -C "$(core_dir)" rev-parse HEAD)" = "$FORK_MAIN"
check "marker gone" bash -c '! grep -q "^\[intelbrew\]" "$1/.git/config"' _ "$(core_dir)"
finish

start "audit 9: interrupted brew switch with the marker: the re-run finishes it"
make_existing "$FORK_URL" upstream
printf 'half\n' >>"$P/Homebrew/VERSION"
"$REAL_GIT" -C "$P/Homebrew" config intelbrew.switching true
run_install "${CUR_ENV[@]}"
check "exit 0" test "$RC" -eq 0
check "brew on the fork tag" brew_at_fork_tag
check "marker gone" bash -c '! grep -q "^\[intelbrew\]" "$1/Homebrew/.git/config"' _ "$P"
finish

start "audit 9: a user's own change with no marker is still refused (brew)"
make_existing "$FORK_URL" upstream
printf 'mine\n' >>"$P/Homebrew/VERSION"
run_install "${CUR_ENV[@]}"
check "nonzero" test "$RC" -ne 0
check "says uncommitted changes" has "has uncommitted changes"
finish

dev_head_case() {  # existing install, HEAD on a newer fork `intelbrew` commit, as brew update leaves it in developer mode
  make_existing "$FORK_URL"
  printf '%s\n' "$ALL3" >"$H/.zshenv"
  "$REAL_GIT" -C "$P/Homebrew" checkout -q -B dev
  echo dev >"$P/Homebrew/DEV"; "$REAL_GIT" -C "$P/Homebrew" add DEV; "$REAL_GIT" -C "$P/Homebrew" commit -qm "intelbrew tip"
  "$REAL_GIT" -C "$P/Homebrew" update-ref refs/remotes/origin/intelbrew HEAD
  "$REAL_GIT" -C "$P/Homebrew" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/intelbrew
}
start "audit 10: developer mode on the fork's default branch: a re-run changes nothing"
dev_head_case
dev_sha="$(brew_head)"
run_install "${CUR_ENV[@]}" HOMEBREW_DEVELOPER=1
check "exit 0" test "$RC" -eq 0
check "already set up" has "Already set up"
check "HEAD not moved" test "$(brew_head)" = "$dev_sha"
check "no checkout ran" bash -c '! grep -q "checkout" "$1"' _ "$LOG"
finish

start "audit 10: without developer mode the same HEAD is put back on the release tag"
dev_head_case
run_install "${CUR_ENV[@]}"
check "exit 0" test "$RC" -eq 0
check "brew on the fork tag" brew_at_fork_tag
finish

start "vm2 nightly: core on the fork but on another branch: switched to the fork's main, branch kept"
make_existing "$FORK_URL"
"$REAL_GIT" -C "$(core_dir)" checkout -q -b intelbrew-staging
printf '%s\n' "$ALL3" >"$H/.zshenv"
run_install "${CUR_ENV[@]}"
check "exit 0" test "$RC" -eq 0
check "not 'already set up'" no_text "Nothing to change"
check "plan names the branch" has "it is on intelbrew-staging, not main"
check "plan says the branch is kept" has '(branch "intelbrew-staging" is kept, not deleted)'
check "on branch main" test "$("$REAL_GIT" -C "$(core_dir)" symbolic-ref --short HEAD)" = main
check "HEAD = fork main" test "$("$REAL_GIT" -C "$(core_dir)" rev-parse HEAD)" = "$FORK_MAIN"
check "old branch kept" "$REAL_GIT" -C "$(core_dir)" rev-parse -q --verify refs/heads/intelbrew-staging
check "origin still the fork" remote_is "$FORK_URL"
before="$(snapshot)"; : >"$LOG"
run_install "${CUR_ENV[@]}"
check "re-run: nothing to change" has "Nothing to change"
check "re-run: no git writes" bash -c "! grep -qE '(set-url|checkout|fetch)' '$LOG'"
finish

start "vm2 nightly: core on the fork with a detached HEAD: switched to main"
make_existing "$FORK_URL"
"$REAL_GIT" -C "$(core_dir)" checkout -q --detach
run_install "${CUR_ENV[@]}"
check "exit 0" test "$RC" -eq 0
check "plan names the detached HEAD" has "it is on (detached HEAD), not main"
check "no branch-kept line" no_text "is kept, not deleted"
check "on branch main" test "$("$REAL_GIT" -C "$(core_dir)" symbolic-ref --short HEAD)" = main
check "HEAD = fork main" test "$("$REAL_GIT" -C "$(core_dir)" rev-parse HEAD)" = "$FORK_MAIN"
finish

start "vm2 nightly: core on another branch with local changes: refuses, changes nothing"
make_existing "$FORK_URL"
"$REAL_GIT" -C "$(core_dir)" checkout -q -b mywork
echo dirty >>"$(core_dir)/Formula.rb"
before="$(snapshot)"
run_install "${CUR_ENV[@]}"
check "exit non-zero" test "$RC" -ne 0
check "names the changes" has "has uncommitted changes"
check "still on mywork" test "$("$REAL_GIT" -C "$(core_dir)" symbolic-ref --short HEAD)" = mywork
check "nothing changed" test "$before" = "$(snapshot)"
finish

printf '\n%d passed, %d failed\n' "$pass" "$fail"
(( fail == 0 )) || { printf 'failed: %s\n' "${failed_names[*]}"; exit 1; }
